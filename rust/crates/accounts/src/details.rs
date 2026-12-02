use std::time::{SystemTime, UNIX_EPOCH};

use ente_core::http::SuccessResponse;
use serde::{Deserialize, de::IgnoredAny};

use crate::{
    AccountsClient, Error, Result,
    admin::Subscription,
    family::{Family, Member},
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountDetails {
    pub email: String,
    pub usage: i64,
    pub file_count: Option<i64>,
    pub storage_bonus: i64,
    pub subscription: Subscription,
    pub family_data: Option<Family>,
}

impl AccountDetails {
    pub fn plan_active(&self) -> bool {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.as_micros() as i64);
        self.plan_active_at(now)
    }

    fn plan_active_at(&self, now_micros: i64) -> bool {
        self.plan_expiry_time() >= now_micros
    }

    pub fn plan_storage(&self) -> i64 {
        self.family()
            .map_or(self.subscription.storage, |family| family.storage)
    }

    pub fn plan_expiry_time(&self) -> i64 {
        self.family()
            .map_or(self.subscription.expiry_time, |family| family.expiry_time)
    }

    pub fn family(&self) -> Option<&Family> {
        self.family_data
            .as_ref()
            .filter(|family| !family.members.is_empty())
    }

    pub fn family_member(&self) -> Option<&Member> {
        self.family()?
            .members
            .iter()
            .find(|member| member.email.trim() == self.email.trim())
    }

    pub fn total_storage(&self) -> i64 {
        self.plan_storage() + self.storage_bonus
    }

    pub fn free_storage(&self) -> i64 {
        let free = self.total_storage() - self.family().map_or(self.usage, Family::usage);
        match self.family_member().and_then(|member| member.storage_limit) {
            Some(limit) => free.min(limit - self.usage),
            None => free,
        }
        .max(0)
    }
}

pub struct Storage {
    pub email: String,
    pub usage: i64,
    pub subscription_storage: i64,
    pub bonus: i64,
    pub family: Option<FamilyStorage>,
}

pub struct FamilyStorage {
    pub storage: i64,
    pub members: Vec<MemberStorage>,
}

pub struct MemberStorage {
    pub email: String,
    pub usage: i64,
    pub active: bool,
    pub limit: Option<i64>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct StorageSummary {
    pub used: i64,
    pub total: i64,
    pub free: i64,
    pub plan_used: i64,
    pub plan_total: i64,
    pub member_limit: Option<i64>,
}

impl Storage {
    pub fn summary(&self) -> StorageSummary {
        let family = self
            .family
            .as_ref()
            .filter(|family| !family.members.is_empty());
        let plan_used = family.map_or(self.usage, |family| {
            family
                .members
                .iter()
                .filter(|member| member.active)
                .map(|member| member.usage)
                .sum()
        });
        let plan_total =
            family.map_or(self.subscription_storage, |family| family.storage) + self.bonus;
        let member_limit = family
            .and_then(|family| {
                family
                    .members
                    .iter()
                    .find(|member| member.email.trim() == self.email.trim())
            })
            .and_then(|member| member.limit);
        let (used, total) =
            member_limit.map_or((plan_used, plan_total), |limit| (self.usage, limit));
        StorageSummary {
            used,
            total,
            free: (total - used).max(0),
            plan_used,
            plan_total,
            member_limit,
        }
    }
}

impl AccountsClient {
    pub async fn account_details(&self) -> Result<AccountDetails> {
        Ok(self.account_details_response(true).await?.json().await?)
    }

    pub async fn account_details_json(&self, memory_count: bool) -> Result<String> {
        let bytes = self
            .account_details_response(memory_count)
            .await?
            .bytes()
            .await?;
        let json = std::str::from_utf8(&bytes).map_err(|error| Error::Decode(error.to_string()))?;
        let json = json.strip_prefix('\u{feff}').unwrap_or(json);
        serde_json::from_str::<IgnoredAny>(json)?;
        Ok(json.to_owned())
    }

    async fn account_details_response(&self, memory_count: bool) -> Result<SuccessResponse> {
        Ok(self
            .api
            .get("/users/details/v2")
            .query(&[("memoryCount", memory_count)])
            .send()
            .await?
            .error_for_code()
            .await?)
    }
}

#[cfg(test)]
mod tests {
    use mockito::Server;
    use serde_json::{Value, json};

    use super::*;
    use crate::test_support::make_client;

    const GB: i64 = 1 << 30;

    fn details(extra: Value) -> AccountDetails {
        let mut value = json!({
            "email": "alice@example.org", "usage": 3 * GB, "fileCount": 339,
            "sharedCollectionsCount": 0, "storageBonus": 10 * GB,
            "subscription": {"productID": "free", "storage": 10 * GB,
                "originalTransactionID": "none", "expiryTime": 4942020944746699i64,
                "paymentProvider": "", "attributes": {}},
        });
        value
            .as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        serde_json::from_value(value).unwrap()
    }

    #[test]
    fn personal_storage_adds_the_bonus_to_the_plan() {
        let details = details(json!({}));
        assert_eq!(details.total_storage(), 20 * GB);
        assert_eq!(details.free_storage(), 17 * GB);
        assert!(details.family().is_none());
        assert!(details.plan_active_at(4942020944746699));
        assert!(!details.plan_active_at(4942020944746700));
    }

    #[test]
    fn family_storage_uses_the_admin_plan_and_member_limits() {
        let family = json!({"familyData": {"storage": 200 * GB, "expiryTime": 4942020944746699i64, "adminBonus": 0,
        "members": [
            {"id": "00000000-0000-4000-8000-00000000000a", "email": "admin@example.org", "status": "SELF", "usage": 50 * GB, "isAdmin": true},
            {"id": "00000000-0000-4000-8000-00000000000b", "email": " alice@example.org ", "status": "ACCEPTED", "usage": 3 * GB, "isAdmin": false, "storageLimit": 5 * GB},
            {"id": "00000000-0000-4000-8000-00000000000c", "email": "new@example.org", "status": "INVITED", "usage": 0, "isAdmin": false}
        ]}});
        let mut details = details(family);
        details.subscription.expiry_time = 1;
        assert_eq!(details.plan_storage(), 200 * GB);
        assert!(details.plan_active_at(2));
        assert_eq!(details.total_storage(), 210 * GB);
        assert_eq!(details.family().unwrap().usage(), 53 * GB);
        assert_eq!(details.free_storage(), 2 * GB);
        assert!(!details.family_member().unwrap().is_admin);
        let details = details.family_data.unwrap();
        assert_eq!(details.members[2].storage_limit, None);
        assert_eq!(details.members[2].usage, 0);
    }

    #[test]
    fn an_empty_family_and_a_missing_file_count_are_not_errors() {
        let details = details(
            json!({"familyData": {"storage": 0, "expiryTime": 0, "adminBonus": 0, "members": []}, "fileCount": null,
            "subscription": {"productID": "50gb_monthly_v4", "storage": 50 * GB, "expiryTime": 1,
                "originalTransactionID": "t", "paymentProvider": "stripe",
                "attributes": {"isCancelled": true}}}),
        );
        assert!(details.family().is_none());
        assert_eq!(details.file_count, None);
        assert_eq!(details.free_storage(), 57 * GB);
    }

    #[test]
    fn free_storage_never_goes_negative() {
        let mut value = json!({"usage": 25 * GB});
        assert_eq!(details(value.clone()).free_storage(), 0);
        value["familyData"] = json!({"storage": 200 * GB, "expiryTime": 1, "adminBonus": 0, "members": [
            {"id": "00000000-0000-4000-8000-00000000000a", "email": "admin@example.org", "status": "SELF", "usage": 50 * GB, "isAdmin": true},
            {"id": "00000000-0000-4000-8000-00000000000b", "email": "other@example.org", "status": "ACCEPTED", "usage": 3 * GB, "isAdmin": false, "storageLimit": GB}
        ]});
        let family = details(value);
        // Not listed among the members: no member cap applies.
        assert!(family.family_member().is_none());
        assert_eq!(family.free_storage(), 157 * GB);
    }

    fn storage(usage: i64, family: Option<FamilyStorage>) -> Storage {
        Storage {
            email: "alice@example.org".into(),
            usage,
            subscription_storage: 10 * GB,
            bonus: 10 * GB,
            family,
        }
    }

    fn member(email: &str, usage: i64, active: bool, limit: Option<i64>) -> MemberStorage {
        MemberStorage {
            email: email.into(),
            usage,
            active,
            limit,
        }
    }

    fn family(alice_limit: Option<i64>, admin_usage: i64) -> Option<FamilyStorage> {
        Some(FamilyStorage {
            storage: 200 * GB,
            members: vec![
                member("admin@example.org", admin_usage, true, None),
                member(" alice@example.org ", 3 * GB, true, alice_limit),
                member("new@example.org", 30 * GB, false, None),
            ],
        })
    }

    #[test]
    fn personal_summary_uses_the_subscription_and_bonus() {
        assert_eq!(
            storage(3 * GB, None).summary(),
            StorageSummary {
                used: 3 * GB,
                total: 20 * GB,
                free: 17 * GB,
                plan_used: 3 * GB,
                plan_total: 20 * GB,
                member_limit: None,
            }
        );
        assert_eq!(storage(25 * GB, None).summary().free, 0);
        let empty_family = Some(FamilyStorage {
            storage: 200 * GB,
            members: vec![],
        });
        assert_eq!(storage(3 * GB, empty_family).summary().total, 20 * GB);
    }

    #[test]
    fn family_summary_counts_active_members_against_the_admin_plan() {
        assert_eq!(
            storage(3 * GB, family(None, 50 * GB)).summary(),
            StorageSummary {
                used: 53 * GB,
                total: 210 * GB,
                free: 157 * GB,
                plan_used: 53 * GB,
                plan_total: 210 * GB,
                member_limit: None,
            }
        );
    }

    #[test]
    fn a_member_limit_replaces_the_family_totals() {
        assert_eq!(
            storage(3 * GB, family(Some(5 * GB), 206 * GB)).summary(),
            StorageSummary {
                used: 3 * GB,
                total: 5 * GB,
                free: 2 * GB,
                plan_used: 209 * GB,
                plan_total: 210 * GB,
                member_limit: Some(5 * GB),
            }
        );
        assert_eq!(storage(6 * GB, family(Some(5 * GB), 0)).summary().free, 0);
    }

    #[tokio::test]
    async fn account_details_json_is_returned_as_sent() {
        let mut server = Server::new_async().await;
        let payload =
            json!({"email": "alïce@example.org", "profileData": {"isTwoFactorEnabled": true}});
        let request = server
            .mock("GET", "/users/details/v2")
            .match_query(mockito::Matcher::UrlEncoded(
                "memoryCount".into(),
                "false".into(),
            ))
            .match_header("x-auth-token", "token")
            .with_header("content-type", "application/json; charset=iso-8859-1")
            .with_body(payload.to_string())
            .expect(1)
            .create_async()
            .await;
        let client = make_client(server.url());
        client.set_auth_token(Some("token".into()));
        let json = client.account_details_json(false).await.unwrap();
        assert_eq!(serde_json::from_str::<Value>(&json).unwrap(), payload);
        request.assert_async().await;
    }

    #[tokio::test]
    async fn malformed_account_details_json_is_rejected_without_its_text() {
        let mut server = Server::new_async().await;
        let client = make_client(server.url());
        client.set_auth_token(Some("token".into()));
        for body in [
            br#"{"email":"alice@example.org","usage":12x3}"#.as_slice(),
            b"{\"email\":\"alice\xff@example.org\",\"usage\":123}".as_slice(),
        ] {
            let request = server
                .mock("GET", "/users/details/v2")
                .match_query(mockito::Matcher::Any)
                .with_header("content-type", "application/json")
                .with_body(body)
                .expect(1)
                .create_async()
                .await;
            let error = client.account_details_json(true).await.unwrap_err();
            assert!(!ente_core::error::chain(&error).contains("alice"));
            request.assert_async().await;
        }
    }

    #[tokio::test]
    async fn account_details_are_fetched_with_the_token() {
        let mut server = Server::new_async().await;
        let details = server
            .mock("GET", "/users/details/v2")
            .match_query(mockito::Matcher::UrlEncoded(
                "memoryCount".into(),
                "true".into(),
            ))
            .match_header("x-auth-token", "token")
            .with_body(
                serde_json::to_string(
                    &json!({"email": "alice@example.org", "usage": 1, "storageBonus": 0,
                "subscription": {"productID": "free", "storage": GB, "expiryTime": 1,
                    "originalTransactionID": "none", "paymentProvider": "", "attributes": {}}}),
                )
                .unwrap(),
            )
            .expect(1)
            .create_async()
            .await;
        let client = make_client(server.url());
        client.set_auth_token(Some("token".into()));
        assert_eq!(client.account_details().await.unwrap().total_storage(), GB);
        details.assert_async().await;
    }
}
