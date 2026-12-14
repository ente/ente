use ente_auth::watch;

pub enum WatchPhase {
    Setup,
    Approval,
    Pending,
    Synced,
    Retiring,
    Disabled,
    Failed,
    Replacement,
    Ambiguous,
}

#[derive(Debug)]
pub enum WatchPhoneError {
    InvalidData,
    PayloadTooLarge,
    WrongEnrollment,
    StaleVault,
}

pub struct WatchSeenStatus {
    pub connected: bool,
    pub data: Vec<u8>,
}

pub struct WatchPhoneUpdate {
    pub record: Option<Vec<u8>>,
    pub phase: WatchPhase,
    pub enrollment_id: Option<String>,
    pub request_id: Option<String>,
    pub envelope: Option<Vec<u8>>,
}

pub struct WatchCode {
    pub id: String,
    pub record: String,
}

pub struct WatchPublish {
    pub update: WatchPhoneUpdate,
    pub omitted: Vec<String>,
}

pub fn watch_refresh(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::refresh(record.as_deref(), &epoch, &seen(statuses)))
}

pub fn watch_approve(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    enrollment_id: String,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::approve(
        record.as_deref(),
        &epoch,
        &seen(statuses),
        &enrollment_id,
    ))
}

pub fn watch_publish(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    codes: Vec<WatchCode>,
    enrollment_id: String,
    vault_epoch: String,
) -> Result<WatchPublish, WatchPhoneError> {
    let (snapshot, omitted) = ente_auth::code::snapshot(
        codes
            .iter()
            .map(|code| (code.id.clone(), code.record.as_str())),
    );
    Ok(WatchPublish {
        update: convert(watch::publish(
            record.as_deref(),
            &epoch,
            &seen(statuses),
            &snapshot,
            &enrollment_id,
            &vault_epoch,
        ))?,
        omitted,
    })
}

pub fn watch_disable(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    enrollment_id: String,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::disable(
        record.as_deref(),
        &epoch,
        &seen(statuses),
        &enrollment_id,
    ))
}

fn seen(statuses: Vec<WatchSeenStatus>) -> Vec<watch::SeenStatus> {
    statuses
        .into_iter()
        .map(|status| watch::SeenStatus {
            connected: status.connected,
            data: status.data,
        })
        .collect()
}

fn convert(update: watch::Result<watch::PhoneUpdate>) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    let update = update.map_err(|error| match error {
        watch::Error::InvalidData => WatchPhoneError::InvalidData,
        watch::Error::PayloadTooLarge => WatchPhoneError::PayloadTooLarge,
        watch::Error::WrongEnrollment => WatchPhoneError::WrongEnrollment,
        watch::Error::StaleVault => WatchPhoneError::StaleVault,
    })?;
    Ok(WatchPhoneUpdate {
        record: update.record,
        phase: match update.phase {
            watch::Phase::Setup => WatchPhase::Setup,
            watch::Phase::Approval => WatchPhase::Approval,
            watch::Phase::Pending => WatchPhase::Pending,
            watch::Phase::Synced => WatchPhase::Synced,
            watch::Phase::Retiring => WatchPhase::Retiring,
            watch::Phase::Disabled => WatchPhase::Disabled,
            watch::Phase::Failed => WatchPhase::Failed,
            watch::Phase::Replacement => WatchPhase::Replacement,
            watch::Phase::Ambiguous => WatchPhase::Ambiguous,
        },
        enrollment_id: update.enrollment_id,
        request_id: update.request_id,
        envelope: update.envelope,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn seen(status: &[u8]) -> Vec<WatchSeenStatus> {
        vec![WatchSeenStatus {
            connected: true,
            data: status.to_vec(),
        }]
    }

    #[test]
    fn publishes_stored_codes_through_the_binding() {
        let (key, enrollment) = watch::generate_key();
        let id = enrollment.id();
        let status = watch::read(Some(&key), None, &[])
            .unwrap()
            .status()
            .unwrap();
        let phone = watch_refresh(None, "e".into(), seen(&status)).unwrap();
        let phone = watch_approve(phone.record, "e".into(), seen(&status), id.clone()).unwrap();
        let codes = vec![
            WatchCode {
                id: "7".into(),
                record:
                    r#""otpauth://totp/Ente:a?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Ente""#
                        .into(),
            },
            WatchCode {
                id: "8".into(),
                record: r#""otpauth://hotp/b?secret=MY&counter=1""#.into(),
            },
            WatchCode {
                id: "9".into(),
                record: r#""otpauth://totp/test?secret=A""#.into(),
            },
        ];
        let published = watch_publish(
            phone.record,
            "e".into(),
            seen(&status),
            codes,
            id,
            "e".into(),
        )
        .unwrap();
        assert_eq!(published.omitted, ["8"]);
        let envelope = published.update.envelope.unwrap();
        let read = watch::read(Some(&key), None, &[&envelope]).unwrap();
        assert_eq!(read.snapshot.entries.len(), 2);
        assert_eq!(read.snapshot.code("7", 59).as_deref(), Some("287082"));
        assert_eq!(read.snapshot.code("9", 59).as_deref(), Some("812658"));
    }
}
