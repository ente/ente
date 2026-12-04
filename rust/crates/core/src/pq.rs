use serde::{Deserialize, Serialize};

use crate::{
    Session, b64,
    crypto::{
        Error, Key, Nonce, PublicKey, Result, SecretKey, hpke, kdf, sealed, secretbox,
        secretbox::EncryptedBox,
    },
};

pub const COLLECTION_KEY: &str = "ente-collection-key";
pub const RECOVERY_KEY: &str = "ente-recovery-key";
pub const FILE_LINK_SECRET: &str = "ente-file-link-secret";
pub const SESSION_TOKEN: &str = "ente-session-token";
pub const ACCOUNT_DELETION_CHALLENGE: &str = "ente-account-deletion-challenge";
pub const LEGACY_KIT_CHALLENGE: &str = "ente-legacy-kit-challenge";

const SECRET_KEY_KEK: &str = "ente-pq-secret-key-kek";

pub const fn aad(id: i64) -> [u8; 8] {
    id.to_be_bytes()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KeyAttributes {
    pub public_key: String,
    pub encrypted_secret_key: String,
    pub secret_key_decryption_nonce: String,
}

impl KeyAttributes {
    pub fn lock(secret_key: &hpke::SecretKey, master_key: &Key) -> Self {
        let locked = secretbox::encrypt(
            secret_key.as_bytes(),
            &kdf::hkdf_sha256(master_key, SECRET_KEY_KEK),
        );
        Self {
            public_key: b64::encode(secret_key.public_key().as_bytes()),
            encrypted_secret_key: b64::encode(&locked.encrypted_data),
            secret_key_decryption_nonce: b64::encode(locked.nonce.as_bytes()),
        }
    }

    pub fn unlock(&self, master_key: &Key) -> Result<hpke::SecretKey> {
        let locked = EncryptedBox {
            encrypted_data: decode(&self.encrypted_secret_key)?,
            nonce: Nonce::try_from_slice(&decode(&self.secret_key_decryption_nonce)?)?,
        };
        let secret_key = hpke::SecretKey::try_from_slice(
            &locked.decrypt(&kdf::hkdf_sha256(master_key, SECRET_KEY_KEK))?,
        )?;
        if b64::encode(secret_key.public_key().as_bytes()) != self.public_key {
            return Err(Error::KeyPairMismatch);
        }
        Ok(secret_key)
    }
}

pub struct Recipient {
    public_key: PublicKey,
    pq_public_key: Option<hpke::PublicKey>,
}

impl Recipient {
    pub fn new(public_key: &str, pq_public_key: Option<&str>) -> Result<Self> {
        Ok(Self {
            public_key: PublicKey::try_from_slice(&decode(public_key)?)?,
            pq_public_key: pq_public_key
                .filter(|key| !key.is_empty())
                .map(|key| hpke::PublicKey::try_from_slice(&decode(key)?))
                .transpose()?,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SealedCopies {
    pub classical: Option<String>,
    pub pq: Option<String>,
}

pub fn seal(
    secret: &[u8],
    recipient: &Recipient,
    statement: &str,
    aad: &[u8],
) -> Result<SealedCopies> {
    let classical =
        || sealed::seal(secret, &recipient.public_key).map(|sealed| b64::encode(&sealed));
    Ok(match &recipient.pq_public_key {
        None => SealedCopies {
            classical: Some(classical()?),
            pq: None,
        },
        Some(key) => SealedCopies {
            // TODO: From March 2027, send only the PQ copy here (`classical: None`). Apps
            // that predate PQ copies then get Museum's "update the app" error for new shares.
            classical: Some(classical()?),
            pq: Some(b64::encode(&hpke::seal(
                secret,
                key,
                statement.as_bytes(),
                aad,
            )?)),
        },
    })
}

#[derive(Debug, Clone, Copy, Default)]
pub struct SealedCopy<'a> {
    pub classical: Option<&'a str>,
    pub pq: Option<&'a str>,
    pub pq_wrapped: Option<&'a str>,
}

pub fn open(
    copy: SealedCopy<'_>,
    secret_key: &SecretKey,
    pq_secret_key: Option<&hpke::SecretKey>,
    statement: &str,
    aad: &[u8],
) -> Result<Vec<u8>> {
    let open_classical = |sealed: &[u8]| sealed::open(sealed, &secret_key.public_key(), secret_key);
    let open_pq = |sealed: &str, statement: &str| {
        hpke::open(
            &decode(sealed)?,
            pq_secret_key.ok_or(Error::DecryptionFailed)?,
            statement.as_bytes(),
            aad,
        )
    };
    if let Some(pq) = present(copy.pq) {
        open_pq(pq, statement)
    } else if let Some(wrapped) = present(copy.pq_wrapped) {
        open_classical(&open_pq(wrapped, &format!("{statement}-wrapped"))?)
    } else if let Some(classical) = present(copy.classical) {
        open_classical(&decode(classical)?)
    } else {
        Err(Error::DecryptionFailed)
    }
}

pub const MARKER: &[(&str, &str)] = &[("pq", "true")];

impl Session {
    pub fn accepts_pq(&self) -> bool {
        self.pq_secret_key().is_some()
    }

    pub fn pq_marker(&self) -> &'static [(&'static str, &'static str)] {
        if self.accepts_pq() { MARKER } else { &[] }
    }

    pub fn recipient(&self) -> Recipient {
        Recipient {
            public_key: self.secret_key.public_key(),
            pq_public_key: self.pq_secret_key().map(hpke::SecretKey::public_key),
        }
    }

    pub fn open_sealed(
        &self,
        copy: SealedCopy<'_>,
        statement: &str,
        aad: &[u8],
    ) -> Result<Vec<u8>> {
        open(copy, &self.secret_key, self.pq_secret_key(), statement, aad)
    }
}

fn present(copy: Option<&str>) -> Option<&str> {
    copy.filter(|copy| !copy.is_empty())
}

fn decode(value: &str) -> Result<Vec<u8>> {
    b64::decode(value).map_err(|_| Error::DecryptionFailed)
}

#[cfg(test)]
mod tests {
    use super::*;

    const AAD: [u8; 8] = aad(42);

    fn recipient(secret_key: &SecretKey, pq_secret_key: Option<&hpke::SecretKey>) -> Recipient {
        Recipient::new(
            &b64::encode(secret_key.public_key().as_bytes()),
            pq_secret_key
                .map(|key| b64::encode(key.public_key().as_bytes()))
                .as_deref(),
        )
        .unwrap()
    }

    #[test]
    fn locks_and_unlocks_the_pq_secret_key() {
        let master_key = Key::generate();
        let secret_key = hpke::SecretKey::generate();
        let attributes = KeyAttributes::lock(&secret_key, &master_key);

        assert_eq!(b64::decode(&attributes.public_key).unwrap().len(), 1216);
        assert_eq!(
            b64::decode(&attributes.encrypted_secret_key).unwrap().len(),
            48
        );
        assert_eq!(attributes.unlock(&master_key).unwrap(), secret_key);
        assert!(attributes.unlock(&Key::generate()).is_err());
        assert!(
            secretbox::decrypt(
                &b64::decode(&attributes.encrypted_secret_key).unwrap(),
                &Nonce::try_from_slice(
                    &b64::decode(&attributes.secret_key_decryption_nonce).unwrap()
                )
                .unwrap(),
                &master_key,
            )
            .is_err()
        );

        let other = KeyAttributes {
            public_key: b64::encode(hpke::SecretKey::generate().public_key().as_bytes()),
            ..attributes
        };
        assert!(matches!(
            other.unlock(&master_key),
            Err(Error::KeyPairMismatch)
        ));
    }

    #[test]
    fn seals_classical_always_and_pq_when_there_is_a_pq_key() {
        let secret_key = SecretKey::generate();
        let pq_secret_key = hpke::SecretKey::generate();
        let secret = [7u8; 32];

        let copies = seal(&secret, &recipient(&secret_key, None), COLLECTION_KEY, &AAD).unwrap();
        assert!(copies.pq.is_none());
        let classical = copies.classical.unwrap();
        assert_eq!(b64::decode(&classical).unwrap().len(), 80);
        let copy = SealedCopy {
            classical: Some(&classical),
            ..Default::default()
        };
        assert_eq!(
            open(copy, &secret_key, None, COLLECTION_KEY, &AAD).unwrap(),
            secret
        );

        let copies = seal(
            &secret,
            &recipient(&secret_key, Some(&pq_secret_key)),
            COLLECTION_KEY,
            &AAD,
        )
        .unwrap();
        let (classical, pq) = (copies.classical.unwrap(), copies.pq.unwrap());
        assert_eq!(b64::decode(&pq).unwrap().len(), 1168);
        let copy = SealedCopy {
            classical: Some(&classical),
            pq: Some(&pq),
            ..Default::default()
        };
        let open_pq = |statement: &str, aad: &[u8], key: Option<&hpke::SecretKey>| {
            open(copy, &secret_key, key, statement, aad)
        };
        assert_eq!(
            open_pq(COLLECTION_KEY, &AAD, Some(&pq_secret_key)).unwrap(),
            secret
        );
        assert!(open_pq(RECOVERY_KEY, &AAD, Some(&pq_secret_key)).is_err());
        assert!(open_pq(COLLECTION_KEY, &aad(43), Some(&pq_secret_key)).is_err());
        assert!(open_pq(COLLECTION_KEY, &AAD, None).is_err());
    }

    #[test]
    fn opens_a_wrapped_classical_copy() {
        let secret_key = SecretKey::generate();
        let pq_secret_key = hpke::SecretKey::generate();
        let secret = [7u8; 32];
        let classical = sealed::seal(&secret, &secret_key.public_key()).unwrap();
        let wrapped = b64::encode(
            &hpke::seal(
                &classical,
                &pq_secret_key.public_key(),
                b"ente-collection-key-wrapped",
                &AAD,
            )
            .unwrap(),
        );
        let copy = SealedCopy {
            pq_wrapped: Some(&wrapped),
            ..Default::default()
        };

        assert_eq!(
            open(
                copy,
                &secret_key,
                Some(&pq_secret_key),
                COLLECTION_KEY,
                &AAD
            )
            .unwrap(),
            secret
        );
        let as_pq = SealedCopy {
            pq: Some(&wrapped),
            ..Default::default()
        };
        assert!(
            open(
                as_pq,
                &secret_key,
                Some(&pq_secret_key),
                COLLECTION_KEY,
                &AAD
            )
            .is_err()
        );
        assert!(
            open(
                SealedCopy::default(),
                &secret_key,
                Some(&pq_secret_key),
                COLLECTION_KEY,
                &AAD
            )
            .is_err()
        );
    }

    #[test]
    fn opens_the_vectors_shared_with_museum() {
        #[derive(Deserialize)]
        struct Vector {
            statement: String,
            id: Option<i64>,
            uuid: Option<String>,
            plaintext: String,
            sealed: String,
        }
        let vectors: Vec<Vector> =
            serde_json::from_str(include_str!("../tests/data/pq_vectors.json")).unwrap();
        let pq_secret_key = hpke::SecretKey::from_bytes(std::array::from_fn(|i| i as u8));
        let secret_key =
            SecretKey::try_from_slice(&std::array::from_fn::<u8, 32, _>(|i| 32 + i as u8)).unwrap();
        let open_vector = |statement: &str, wrapped: bool| {
            let name = if wrapped {
                format!("{statement}-wrapped")
            } else {
                statement.to_owned()
            };
            let vector = vectors.iter().find(|v| v.statement == name).unwrap();
            let bound = match (&vector.id, &vector.uuid) {
                (Some(id), _) => aad(*id).to_vec(),
                (None, Some(uuid)) => uuid
                    .replace('-', "")
                    .as_bytes()
                    .chunks(2)
                    .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
                    .collect(),
                (None, None) => unreachable!(),
            };
            let copy = if wrapped {
                SealedCopy {
                    pq_wrapped: Some(&vector.sealed),
                    ..Default::default()
                }
            } else {
                SealedCopy {
                    pq: Some(&vector.sealed),
                    ..Default::default()
                }
            };
            assert_eq!(
                open(copy, &secret_key, Some(&pq_secret_key), statement, &bound).unwrap(),
                b64::decode(&vector.plaintext).unwrap(),
                "{name}"
            );
        };
        for statement in [
            COLLECTION_KEY,
            RECOVERY_KEY,
            FILE_LINK_SECRET,
            SESSION_TOKEN,
            ACCOUNT_DELETION_CHALLENGE,
            LEGACY_KIT_CHALLENGE,
        ] {
            open_vector(statement, false);
        }
        for statement in [COLLECTION_KEY, RECOVERY_KEY, FILE_LINK_SECRET] {
            open_vector(statement, true);
        }
        assert_eq!(vectors.len(), 9);

        assert_eq!(
            b64::encode(
                kdf::hkdf_sha256(
                    &Key::from_bytes(std::array::from_fn(|i| i as u8)),
                    SECRET_KEY_KEK
                )
                .as_bytes()
            ),
            "2YvB8y67K5ndkXmIVevN+KhCgOBFOMxwVmYu/kudJT4="
        );
    }
}
