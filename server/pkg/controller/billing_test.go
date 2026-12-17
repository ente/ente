package controller

import (
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/billing"
)

func TestShouldSkipVerifiedSubscriptionReplacement(t *testing.T) {
	now := int64(10_000_000_000_000)
	appStoreGrace := billing.ProviderToExpiryGracePeriodMap[ente.AppStore]
	paid := func(provider ente.PaymentProvider, transactionID string, expiry int64) ente.Subscription {
		return ente.Subscription{
			ProductID:             "paid",
			PaymentProvider:       provider,
			OriginalTransactionID: transactionID,
			ExpiryTime:            expiry,
		}
	}

	tests := []struct {
		name     string
		current  ente.Subscription
		verified ente.Subscription
		want     bool
	}{
		{
			name:     "rejects receipt beyond provider grace",
			current:  paid(ente.Stripe, "stripe", now+15),
			verified: paid(ente.AppStore, "apple", now-appStoreGrace-1),
			want:     true,
		},
		{
			name:     "accepts receipt within provider grace for free account",
			current:  ente.Subscription{ProductID: ente.FreePlanProductID},
			verified: paid(ente.AppStore, "apple", now-appStoreGrace+1),
		},
		{
			name:     "accepts cross-provider switch within provider grace",
			current:  paid(ente.Stripe, "stripe", now+45),
			verified: paid(ente.AppStore, "apple", now-appStoreGrace+1),
		},
		{
			name:     "rejects older Play purchase with a different token",
			current:  paid(ente.PlayStore, "new-token", now+45),
			verified: paid(ente.PlayStore, "old-token", now+30),
			want:     true,
		},
		{
			name:     "accepts newer Play purchase with a different token",
			current:  paid(ente.PlayStore, "old-token", now+30),
			verified: paid(ente.PlayStore, "new-token", now+45),
		},
		{
			name:     "rejects older version of the same subscription",
			current:  paid(ente.AppStore, "apple", now+45),
			verified: paid(ente.AppStore, "apple", now+30),
			want:     true,
		},
		{
			name: "accepts App Store product change with earlier expiry",
			current: ente.Subscription{
				ProductID: "old", PaymentProvider: ente.AppStore, OriginalTransactionID: "apple", ExpiryTime: now + 45,
			},
			verified: ente.Subscription{
				ProductID: "new", PaymentProvider: ente.AppStore, OriginalTransactionID: "apple", ExpiryTime: now + 30,
			},
		},
		{
			name: "accepts Play Store product change with earlier expiry",
			current: ente.Subscription{
				ProductID: "old", PaymentProvider: ente.PlayStore, OriginalTransactionID: "old-token", ExpiryTime: now + 45,
			},
			verified: ente.Subscription{
				ProductID: "new", PaymentProvider: ente.PlayStore, OriginalTransactionID: "new-token", ExpiryTime: now + 30,
			},
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if got := shouldSkipVerifiedSubscriptionReplacement(test.current, test.verified, now); got != test.want {
				t.Fatalf("shouldSkipVerifiedSubscriptionReplacement() = %t, want %t", got, test.want)
			}
		})
	}
}

func TestGetAllPlans(t *testing.T) {
	controller := &BillingController{
		BillingPlansPerAccount: ente.BillingPlansPerAccount{
			ente.StripeUS: {
				"EU": {{ID: "eu-plan", Price: "€2.99"}},
				"GB": {{ID: "gb-plan", Price: "£2.99"}},
				"US": {{ID: "us-plan", Price: "$2.99"}},
			},
		},
	}

	tests := []struct {
		name        string
		countryCode string
		wantID      string
	}{
		{name: "eurozone Germany maps to EU", countryCode: "DE", wantID: "eu-plan"},
		{name: "eurozone Bulgaria maps to EU", countryCode: "BG", wantID: "eu-plan"},
		{name: "non-EUR Czechia falls back to US", countryCode: "CZ", wantID: "us-plan"},
		{name: "non-EUR Denmark falls back to US", countryCode: "DK", wantID: "us-plan"},
		{name: "non-EUR Hungary falls back to US", countryCode: "HU", wantID: "us-plan"},
		{name: "non-EUR Poland falls back to US", countryCode: "PL", wantID: "us-plan"},
		{name: "non-EUR Romania falls back to US", countryCode: "RO", wantID: "us-plan"},
		{name: "non-EUR Sweden falls back to US", countryCode: "SE", wantID: "us-plan"},
		{name: "explicit GB uses GB plans", countryCode: "GB", wantID: "gb-plan"},
		{name: "unknown country falls back to US", countryCode: "ZZ", wantID: "us-plan"},
		{name: "empty country falls back to US", countryCode: "", wantID: "us-plan"},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got := controller.getAllPlans(test.countryCode, ente.StripeUS)
			if len(got) != 1 || got[0].ID != test.wantID {
				t.Fatalf("getAllPlans(%q) = %+v, want ID %q", test.countryCode, got, test.wantID)
			}
		})
	}
}
