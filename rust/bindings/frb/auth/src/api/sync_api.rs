use ente_auth::WrappedKey;
use ente_frb_lib::session::Session;
use uuid::Uuid;

pub enum AuthSyncError {
    Unauthorized,
    Other { message: String },
}

impl From<ente_auth::Error> for AuthSyncError {
    fn from(error: ente_auth::Error) -> Self {
        match &error {
            ente_auth::Error::Http(http) if http.status_code() == Some(401) => Self::Unauthorized,
            _ => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

impl From<uuid::Error> for AuthSyncError {
    fn from(error: uuid::Error) -> Self {
        Self::Other {
            message: error.to_string(),
        }
    }
}

pub struct AuthKey {
    pub encrypted_key: String,
    pub header: String,
}

pub struct AuthEntity {
    pub id: String,
    pub encrypted_data: String,
    pub header: String,
    pub created_at: i64,
    pub updated_at: i64,
}

pub struct AuthDiffPage {
    pub entities: Vec<AuthEntity>,
    pub deleted_ids: Vec<String>,
    pub next_cursor: i64,
    pub has_more: bool,
    pub server_time: Option<i64>,
}

pub async fn fetch_key(session: &Session) -> Result<Option<AuthKey>, AuthSyncError> {
    let key = ente_auth::fetch_key(session.as_ref()).await?;
    Ok(key.map(|key| AuthKey {
        encrypted_key: key.encrypted_key,
        header: key.header,
    }))
}

pub async fn create_key(session: &Session, key: AuthKey) -> Result<(), AuthSyncError> {
    let key = WrappedKey {
        encrypted_key: key.encrypted_key,
        header: key.header,
    };
    Ok(ente_auth::create_key(session.as_ref(), &key).await?)
}

pub async fn get_diff(session: &Session, since_time: i64) -> Result<AuthDiffPage, AuthSyncError> {
    let page = ente_auth::diff(session.as_ref(), since_time).await?;
    let mut entities = Vec::new();
    let mut deleted_ids = Vec::new();
    for entity in page.entities {
        if entity.is_deleted {
            deleted_ids.push(entity.id.to_string());
            continue;
        }
        let (Some(encrypted_data), Some(header)) = (entity.encrypted_data, entity.header) else {
            return Err(ente_auth::Error::InvalidRecord.into());
        };
        entities.push(AuthEntity {
            id: entity.id.to_string(),
            encrypted_data,
            header,
            created_at: entity.created_at,
            updated_at: entity.updated_at,
        });
    }
    Ok(AuthDiffPage {
        entities,
        deleted_ids,
        next_cursor: page.next_cursor,
        has_more: page.has_more,
        server_time: page.server_time,
    })
}

pub async fn create_entity(
    session: &Session,
    encrypted_data: String,
    header: String,
) -> Result<String, AuthSyncError> {
    let id = ente_auth::create_entity(session.as_ref(), &encrypted_data, &header).await?;
    Ok(id.to_string())
}

pub async fn update_entity(
    session: &Session,
    id: String,
    encrypted_data: String,
    header: String,
) -> Result<(), AuthSyncError> {
    let id = Uuid::try_parse(&id)?;
    Ok(ente_auth::update_entity(session.as_ref(), id, &encrypted_data, &header).await?)
}

pub async fn delete_entity(session: &Session, id: String) -> Result<(), AuthSyncError> {
    let id = Uuid::try_parse(&id)?;
    Ok(ente_auth::delete_entity(session.as_ref(), id).await?)
}
