use ente_core::{b64, crypto::hash::hmac_sha256};

use crate::{Error, Result, models::TwoFactorType};

pub(crate) fn validate_auth_token(token: &[u8]) -> Result<()> {
    if token.len() != b"auth-token".len() + 32 || !token.starts_with(b"auth-token") {
        return Err(Error::Protocol("Invalid login token".into()));
    }
    Ok(())
}

pub(crate) fn challenge<'a>(plaintext: &'a str, prefix: &str) -> Result<&'a str> {
    plaintext
        .strip_prefix(prefix)
        .filter(|challenge| !challenge.is_empty())
        .ok_or_else(|| Error::Protocol("Invalid challenge".into()))
}

pub(crate) fn recovery_proof(
    secret: &str,
    factor: TwoFactorType,
    session_id: &str,
) -> Result<String> {
    let factor = match factor {
        TwoFactorType::Totp => "totp",
        TwoFactorType::Passkey => "passkey",
    };
    Ok(b64::encode(&hmac_sha256(
        secret.as_bytes(),
        format!("recovery:{factor}:{session_id}").as_bytes(),
    )?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_auth_token_requires_prefix_and_32_byte_secret() {
        assert!(validate_auth_token(&[b"auth-token".as_slice(), &[1; 32]].concat()).is_ok());
        for token in [
            vec![1; 32],
            [b"auth-token".as_slice(), &[1; 31]].concat(),
            [b"auth-token".as_slice(), &[1; 33]].concat(),
            b"delete-jwtheader.payload.signature".to_vec(),
        ] {
            assert!(validate_auth_token(&token).is_err());
        }
    }

    #[test]
    fn challenge_requires_non_empty_prefix() {
        assert_eq!(challenge("delete-jwtjwt", "delete-jwt").unwrap(), "jwt");
        for plaintext in [
            "jwt",
            "delete-jwt",
            &format!("auth-token{}", "a".repeat(32)),
        ] {
            assert!(challenge(plaintext, "delete-jwt").is_err());
        }
    }

    #[test]
    fn recovery_proof_binds_factor_and_session() {
        let totp = recovery_proof("SECRET", TwoFactorType::Totp, "session-1").unwrap();
        let passkey = recovery_proof("SECRET", TwoFactorType::Passkey, "session-1").unwrap();
        let other_session = recovery_proof("SECRET", TwoFactorType::Totp, "session-2").unwrap();
        assert_ne!(totp, passkey);
        assert_ne!(totp, other_session);
    }
}
