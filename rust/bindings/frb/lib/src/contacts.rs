use flutter_rust_bridge::frb;

use crate::session::Session;

pub mod types;
pub use types::{
    AttachmentType, ContactData, ContactDiffOutput, ContactRecord, ContactRecordOutput,
    ProfilePictureOutput, WrappedRootContactKey,
};

#[frb(non_opaque)]
pub enum ContactsError {
    Network { message: String },
    Other { message: String },
}

impl From<ente_contacts::Error> for ContactsError {
    fn from(error: ente_contacts::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ente_contacts::Error::Http(ente_core::http::Error::Network(_)) => {
                Self::Network { message }
            }
            _ => Self::Other { message },
        }
    }
}

pub async fn create_contact(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    data: ContactData,
) -> Result<ContactRecordOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output =
        ente_contacts::create_contact(session.as_ref(), key.as_ref(), &data.into()).await?;
    Ok(ContactRecordOutput {
        record: output.value.into(),
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

pub async fn get_diff(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    since_time: i64,
    limit: u16,
) -> Result<ContactDiffOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output = ente_contacts::get_diff(session.as_ref(), key.as_ref(), since_time, limit).await?;
    Ok(ContactDiffOutput {
        records: output.value.into_iter().map(Into::into).collect(),
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

pub async fn update_contact(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    contact_id: String,
    data: ContactData,
) -> Result<ContactRecordOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output =
        ente_contacts::update_contact(session.as_ref(), key.as_ref(), &contact_id, &data.into())
            .await?;
    Ok(ContactRecordOutput {
        record: output.value.into(),
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

pub async fn delete_contact(session: &Session, contact_id: String) -> Result<(), ContactsError> {
    ente_contacts::delete_contact(session.as_ref(), &contact_id)
        .await
        .map_err(Into::into)
}

pub async fn set_attachment(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    contact_id: String,
    attachment_type: AttachmentType,
    attachment_bytes: Vec<u8>,
) -> Result<ContactRecordOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output = ente_contacts::set_attachment(
        session.as_ref(),
        key.as_ref(),
        &contact_id,
        attachment_type.into(),
        &attachment_bytes,
    )
    .await?;
    Ok(ContactRecordOutput {
        record: output.value.into(),
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

pub async fn delete_attachment(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    contact_id: String,
    attachment_type: AttachmentType,
) -> Result<ContactRecordOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output = ente_contacts::delete_attachment(
        session.as_ref(),
        key.as_ref(),
        &contact_id,
        attachment_type.into(),
    )
    .await?;
    Ok(ContactRecordOutput {
        record: output.value.into(),
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

pub async fn get_profile_picture(
    session: &Session,
    wrapped_root_contact_key: Option<WrappedRootContactKey>,
    contact_id: String,
) -> Result<ProfilePictureOutput, ContactsError> {
    let key = wrapped_root_contact_key.map(Into::into);
    let output =
        ente_contacts::get_profile_picture(session.as_ref(), key.as_ref(), &contact_id).await?;
    Ok(ProfilePictureOutput {
        bytes: output.value,
        wrapped_root_contact_key: output.wrapped_root_contact_key.map(Into::into),
    })
}

#[cfg(test)]
mod tests {
    use std::net::TcpListener;

    use ente_core::http::{Api, ApiConfig, Error as HttpError, Http};

    use super::ContactsError;

    fn closed_port_network_error() -> HttpError {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind ephemeral port");
        let port = listener.local_addr().unwrap().port();
        drop(listener);
        let api = Api::new(
            Http::new().unwrap(),
            ApiConfig::new(format!("http://127.0.0.1:{port}")),
        );
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let error = rt.block_on(api.ping()).unwrap_err();
        assert!(matches!(error, HttpError::Network(_)), "unexpected {error}");
        error
    }

    #[test]
    fn http_network_errors_map_to_the_network_variant() {
        let error = ContactsError::from(ente_contacts::Error::Http(closed_port_network_error()));
        assert!(matches!(error, ContactsError::Network { .. }));
    }

    #[test]
    fn http_status_errors_stay_on_the_other_variant() {
        let error = ContactsError::from(ente_contacts::Error::Http(HttpError::Http {
            status: 500,
            path: "/contacts/diff".into(),
        }));
        assert!(matches!(
            error,
            ContactsError::Other { message } if message == "HTTP 500 at /contacts/diff"
        ));
    }
}
