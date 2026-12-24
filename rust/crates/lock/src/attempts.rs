use serde::{Deserialize, Serialize};

pub struct AttemptStatus {
    pub logout: bool,
    pub cooldown_ms: i64,
    pub remaining_ms: i64,
    pub reservation: Option<Attempt>,
}

pub struct AttemptCheck {
    pub attempt: Attempt,
    pub clamped: Option<Attempt>,
    pub status: AttemptStatus,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Attempt {
    pub failed_attempts: i64,
    pub cooldown_until: Option<i64>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct AttemptRecord {
    v: u8,
    failed_attempts: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cooldown_until: Option<i64>,
}

impl Attempt {
    pub fn decode(encoded: &str) -> Result<Self, crate::Error> {
        let record: AttemptRecord =
            serde_json::from_str(encoded).map_err(|_| crate::Error::InvalidRecord)?;
        if record.v != 1 || record.failed_attempts < 0 {
            return Err(crate::Error::InvalidRecord);
        }
        Ok(Self {
            failed_attempts: record.failed_attempts,
            cooldown_until: record.cooldown_until,
        })
    }

    pub fn encode(&self) -> Result<String, serde_json::Error> {
        serde_json::to_string(&AttemptRecord {
            v: 1,
            failed_attempts: self.failed_attempts,
            cooldown_until: self.cooldown_until,
        })
    }

    pub fn clamped(&self, now_ms: i64) -> Option<Self> {
        let until = self.cooldown_until?;
        let latest =
            now_ms.saturating_add(self.remaining_ms(now_ms, cooldown_ms(self.failed_attempts)));
        (until > latest).then_some(Self {
            failed_attempts: self.failed_attempts,
            cooldown_until: Some(latest),
        })
    }

    pub fn check_encoded(
        encoded: Option<&str>,
        now_ms: i64,
        logged_in: bool,
    ) -> Result<AttemptCheck, crate::Error> {
        let decoded = encoded.map(Self::decode).transpose()?.unwrap_or_default();
        let clamped = decoded.clamped(now_ms);
        let attempt = clamped.unwrap_or(decoded);
        let status = attempt.status(now_ms, logged_in);
        Ok(AttemptCheck {
            attempt,
            clamped,
            status,
        })
    }

    pub(crate) fn into_boot_clock(self, wall_now_ms: i64, boot_now_ms: i64) -> Self {
        let remaining = self.remaining_ms(wall_now_ms, cooldown_ms(self.failed_attempts));
        Self {
            cooldown_until: (remaining > 0).then(|| boot_now_ms.saturating_add(remaining)),
            ..self
        }
    }

    fn remaining_ms(&self, now_ms: i64, duration: i64) -> i64 {
        self.cooldown_until
            .map_or(0, |until| until.saturating_sub(now_ms).clamp(0, duration))
    }

    pub fn status(&self, now_ms: i64, logged_in: bool) -> AttemptStatus {
        let count = self.failed_attempts;
        let duration = cooldown_ms(count);
        let remaining_ms = self.remaining_ms(now_ms, duration);
        let logout = logged_in && count >= 10;
        let reservation = (!logout && remaining_ms == 0).then(|| {
            let failed_attempts = count.saturating_add(1);
            let delay = cooldown_ms(failed_attempts);
            Self {
                failed_attempts,
                cooldown_until: (delay > 0).then(|| now_ms.saturating_add(delay)),
            }
        });
        AttemptStatus {
            logout,
            cooldown_ms: duration,
            remaining_ms,
            reservation,
        }
    }
}

fn cooldown_ms(count: i64) -> i64 {
    if count < 5 {
        return 0;
    }
    let exponent = (count - 5).min(62);
    // Flutter stores durations as signed microseconds.
    30_000_i64
        .saturating_mul(1 << exponent)
        .min(i64::MAX / 1000)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_attempt_records_and_rejects_bad_input() {
        let attempt = Attempt {
            failed_attempts: 6,
            cooldown_until: Some(90_000),
        };
        let encoded = attempt.encode().unwrap();
        assert_eq!(Attempt::decode(&encoded).unwrap(), attempt);

        let without_cooldown = Attempt {
            failed_attempts: 2,
            cooldown_until: None,
        };
        let encoded_no_cd = without_cooldown.encode().unwrap();
        assert!(!encoded_no_cd.contains("cooldownUntil"));
        assert_eq!(Attempt::decode(&encoded_no_cd).unwrap(), without_cooldown);

        for bad in [
            r#"{"v":2,"failedAttempts":1}"#,
            r#"{"v":1,"failedAttempts":-1}"#,
            r#"not json"#,
        ] {
            assert!(Attempt::decode(bad).is_err(), "expected err for {bad}");
        }
    }

    #[test]
    fn clamps_post_reboot_cooldown_to_duration() {
        let attempt = Attempt {
            failed_attempts: 5,
            cooldown_until: Some(500_000),
        };
        assert_eq!(
            attempt.clamped(1_000),
            Some(Attempt {
                failed_attempts: 5,
                cooldown_until: Some(31_000),
            })
        );
        assert_eq!(attempt.clamped(480_000), None);
    }

    #[test]
    fn checks_encoded_attempts_with_fallback_and_clamping() {
        let initial = Attempt::check_encoded(None, 1_000, true).unwrap();
        assert_eq!(initial.attempt, Attempt::default());
        assert_eq!(initial.clamped, None);
        assert!(!initial.status.logout);
        assert_eq!(
            initial.status.reservation,
            Some(Attempt {
                failed_attempts: 1,
                cooldown_until: None,
            })
        );

        let oversized = Attempt {
            failed_attempts: 5,
            cooldown_until: Some(500_000),
        }
        .encode()
        .unwrap();
        let checked = Attempt::check_encoded(Some(&oversized), 1_000, true).unwrap();
        assert_eq!(
            checked.clamped,
            Some(Attempt {
                failed_attempts: 5,
                cooldown_until: Some(31_000),
            })
        );
        assert_eq!(checked.attempt.failed_attempts, 5);
        assert_eq!(checked.status.remaining_ms, 30_000);
        assert!(checked.status.reservation.is_none());

        assert!(Attempt::check_encoded(Some("not json"), 1_000, true).is_err());
    }
}
