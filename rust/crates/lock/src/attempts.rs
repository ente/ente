pub struct AttemptStatus {
    pub logout: bool,
    pub cooldown_ms: i64,
    pub remaining_ms: i64,
    pub reservation: Option<Attempt>,
}

#[derive(Default)]
pub struct Attempt {
    pub failed_attempts: i64,
    pub cooldown_until: Option<i64>,
}

impl Attempt {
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
