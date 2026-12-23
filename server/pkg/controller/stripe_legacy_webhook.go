package controller

import (
	"encoding/json"

	"github.com/stripe/stripe-go/v87"
	"github.com/stripe/stripe-go/v87/webhook"
)

func constructStripeWebhookEvent(payload []byte, header string, secret string) (stripe.Event, error) {
	return webhook.ConstructEventWithOptions(payload, header, secret, webhook.ConstructEventOptions{
		IgnoreAPIVersionMismatch: true,
	})
}

func extractStripeInvoiceSubscriptionID(raw json.RawMessage, invoice stripe.Invoice) string {
	if invoice.Parent != nil &&
		invoice.Parent.SubscriptionDetails != nil &&
		invoice.Parent.SubscriptionDetails.Subscription != nil &&
		invoice.Parent.SubscriptionDetails.Subscription.ID != "" {
		return invoice.Parent.SubscriptionDetails.Subscription.ID
	}
	return extractLegacyIDField(raw, "subscription")
}

func extractStripeSubscriptionCurrentPeriodEnd(raw json.RawMessage, sub stripe.Subscription) (int64, bool) {
	if sub.Items != nil && len(sub.Items.Data) > 0 && sub.Items.Data[0].CurrentPeriodEnd > 0 {
		return sub.Items.Data[0].CurrentPeriodEnd, true
	}
	if len(raw) == 0 {
		return 0, false
	}
	var legacy struct {
		CurrentPeriodEnd int64 `json:"current_period_end"`
	}
	if err := json.Unmarshal(raw, &legacy); err != nil || legacy.CurrentPeriodEnd <= 0 {
		return 0, false
	}
	return legacy.CurrentPeriodEnd, true
}

func extractLegacyPaymentIntentInvoiceID(raw json.RawMessage) string {
	return extractLegacyIDField(raw, "invoice")
}

func extractLegacyIDField(raw json.RawMessage, field string) string {
	if len(raw) == 0 {
		return ""
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return ""
	}
	val, ok := fields[field]
	if !ok || len(val) == 0 {
		return ""
	}
	var id string
	if err := json.Unmarshal(val, &id); err == nil {
		return id
	}
	var obj struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(val, &obj); err == nil {
		return obj.ID
	}
	return ""
}
