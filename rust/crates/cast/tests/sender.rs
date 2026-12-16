#![cfg(feature = "museum")]

use ente_cast::{ReceiverCredentials, sender};
use ente_collections::{ShareableCollection, client};
use ente_core::{Session, b64, http};
use ente_test_support::{Museum, TestResult, account_fixture, photos_fixture};
use serde_json::{Value, json};
use uuid::Uuid;

#[test]
fn pair_and_revoke_cast_devices() -> TestResult {
    Museum::run_async(|endpoint| async move {
        let account = account_fixture::create_account(&endpoint, "cast").await?;
        let session = account.session(&endpoint, "cast-sender")?;
        let (id, key) = photos_fixture::create_album(&session, "Trip").await?;
        let page = client::diff(&session, 0).await?;
        let album = page.collections.iter().find(|c| c.id == id).unwrap();
        let collection = ShareableCollection {
            id,
            key: &key,
            encrypted_name: album.encrypted_name.as_deref(),
            name_decryption_nonce: album.name_decryption_nonce.as_deref(),
        };

        let (first, code) = pair_device(&session, &endpoint, collection, false).await?;
        let (second, _) = pair_device(&session, &endpoint, collection, true).await?;
        assert_eq!(sender::list(&session).await?.len(), 2);
        assert!(matches!(
            sender::pair(&session, &code, collection).await,
            Err(sender::PairError::Http(http::Error::Api { status: 409, code, .. }))
                if code == "CONFLICT"
        ));
        sender::revoke(&session, first).await?;
        assert!(matches!(
            sender::pair(&session, &code, collection).await,
            Err(sender::PairError::DeviceNotFound)
        ));
        let devices = sender::list(&session).await?;
        assert_eq!(devices.len(), 1);
        assert_eq!(devices[0].device_id, second);
        assert_eq!(devices[0].collection_id, id);
        sender::revoke(&session, second).await?;
        assert!(sender::list(&session).await?.is_empty());
        Ok(())
    })
}

async fn pair_device(
    session: &Session,
    endpoint: &str,
    collection: ShareableCollection<'_>,
    pq: bool,
) -> TestResult<(Uuid, String)> {
    let http = session.api.http();
    let receiver = ReceiverCredentials::generate();
    let registered: Value = http
        .post(&format!("{endpoint}/cast/device-info"))
        .json(&json!({
            "publicKey": receiver.public_key(),
            "pqPublicKey": pq.then(|| receiver.pq_public_key()),
        }))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let code = registered["deviceCode"]
        .as_str()
        .ok_or("missing deviceCode")?;
    let device_id = sender::pair(session, code, collection)
        .await?
        .ok_or("missing deviceID")?;

    let data: Value = http
        .get(&format!("{endpoint}/cast/cast-data/{code}"))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let encrypted = data["encCastData"].as_str().ok_or("missing encCastData")?;
    let payload = receiver.open_payload(encrypted)?;
    assert_eq!(payload.collection_id, collection.id);
    assert_eq!(
        payload.collection_key,
        b64::encode(collection.key.as_bytes())
    );
    http.get(&format!("{endpoint}/cast/info"))
        .header("X-Cast-Access-Token", &payload.cast_token)
        .send()
        .await?
        .error_for_status()?;
    Ok((device_id, code.to_owned()))
}
