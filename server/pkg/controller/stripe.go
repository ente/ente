package controller

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/ente/museum/pkg/controller/commonbilling"

	"github.com/ente/museum/pkg/controller/discord"
	"github.com/ente/museum/pkg/controller/offer"
	"github.com/ente/museum/pkg/repo/storagebonus"

	"github.com/ente/museum/ente"
	emailCtrl "github.com/ente/museum/pkg/controller/email"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/billing"
	"github.com/ente/museum/pkg/utils/email"
	timeUtil "github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	log "github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/stripe/stripe-go/v87"
	"github.com/stripe/stripe-go/v87/webhook"
	"golang.org/x/text/currency"
)

type StripeController struct {
	StripeClients          ente.StripeClientPerAccount
	BillingPlansPerAccount ente.BillingPlansPerAccount
	BillingRepo            *repo.BillingRepository
	FileRepo               *repo.FileRepository
	UserRepo               *repo.UserRepository
	StorageBonusRepo       *storagebonus.Repository
	DiscordController      *discord.DiscordController
	EmailNotificationCtrl  *emailCtrl.EmailNotificationController
	OfferController        *offer.OfferController
	CommonBillCtrl         *commonbilling.Controller
}

const (
	BufferPeriodOnPaymentFailureInDays             = 7
	stripeRequestTimeout                           = 60 * time.Second
	subscriptionPaymentBehaviorAllowIncomplete     = "allow_incomplete"
	subscriptionPaymentBehaviorPendingIfIncomplete = "pending_if_incomplete"
	subscriptionProrationBehaviorAlwaysInvoice     = "always_invoice"
)

func NewStripeController(plans ente.BillingPlansPerAccount, stripeClients ente.StripeClientPerAccount, billingRepo *repo.BillingRepository, fileRepo *repo.FileRepository, userRepo *repo.UserRepository, storageBonusRepo *storagebonus.Repository, discordController *discord.DiscordController, emailNotificationController *emailCtrl.EmailNotificationController, offerController *offer.OfferController, commonBillCtrl *commonbilling.Controller) *StripeController {
	return &StripeController{
		StripeClients:          stripeClients,
		BillingRepo:            billingRepo,
		FileRepo:               fileRepo,
		UserRepo:               userRepo,
		BillingPlansPerAccount: plans,
		StorageBonusRepo:       storageBonusRepo,
		DiscordController:      discordController,
		EmailNotificationCtrl:  emailNotificationController,
		OfferController:        offerController,
		CommonBillCtrl:         commonBillCtrl,
	}
}

func (c *StripeController) getStripeClient(country ente.StripeAccountCountry) (*stripe.Client, error) {
	stripeClient := c.StripeClients[country]
	if stripeClient == nil {
		return nil, stacktrace.NewError("stripe client not found for account country %s", country)
	}
	return stripeClient, nil
}

func (c *StripeController) GetCheckoutSession(productID string, userID int64, redirectRootURL string) (ente.CheckoutSession, error) {
	if productID == "" {
		return ente.CheckoutSession{}, stacktrace.Propagate(ente.ErrBadRequest, "")
	}
	ctx, cancel := newStripeContext()
	defer cancel()
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return ente.CheckoutSession{}, stacktrace.Propagate(err, "")
	}
	hasActivePaidSubscription := billing.IsActivePaidPlan(subscription)
	hasStripeSubscription := subscription.PaymentProvider == ente.Stripe
	if hasActivePaidSubscription {
		if hasStripeSubscription {
			return ente.CheckoutSession{}, stacktrace.Propagate(ente.ErrBadRequest, "")
		} else if !subscription.Attributes.IsCancelled {
			return ente.CheckoutSession{}, stacktrace.Propagate(ente.ErrBadRequest, "")
		}
	}
	if hasStripeSubscription {
		stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
		if err != nil {
			return ente.CheckoutSession{}, err
		}
		stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, subscription.OriginalTransactionID, nil)
		if err != nil {
			return ente.CheckoutSession{}, stacktrace.Propagate(err, "")
		}
		if stripeSubscription.Status != stripe.SubscriptionStatusCanceled {
			return ente.CheckoutSession{}, stacktrace.Propagate(ente.ErrBadRequest, "")
		}
		if err := c.voidUnpaidSubscriptionInvoices(ctx, stripeClient, stripeSubscription.ID); err != nil {
			return ente.CheckoutSession{}, stacktrace.Propagate(err, "")
		}
	}
	stripeSuccessURL := redirectRootURL + viper.GetString("stripe.path.success")
	stripeCancelURL := redirectRootURL + viper.GetString("stripe.path.cancel")
	params := &stripe.CheckoutSessionCreateParams{
		ClientReferenceID: new(strconv.FormatInt(userID, 10)),
		SuccessURL:        new(stripeSuccessURL),
		CancelURL:         new(stripeCancelURL),
		Mode:              new(string(stripe.CheckoutSessionModeSubscription)),
		LineItems: []*stripe.CheckoutSessionCreateLineItemParams{
			{
				Price:    new(productID),
				Quantity: new(int64(1)),
			},
		},
		AllowPromotionCodes: new(true),
		SubscriptionData: &stripe.CheckoutSessionCreateSubscriptionDataParams{
			BillingMode: &stripe.CheckoutSessionCreateSubscriptionDataBillingModeParams{
				Type: new(string(stripe.SubscriptionBillingModeTypeClassic)),
			},
		},
	}
	var stripeClient *stripe.Client
	if subscription.PaymentProvider == ente.Stripe {
		stripeClient, err = c.getStripeClient(subscription.Attributes.StripeAccountCountry)
		if err != nil {
			return ente.CheckoutSession{}, err
		}
		params.Customer = new(subscription.Attributes.CustomerID)
	} else {
		stripeClient, err = c.getStripeClient(ente.DefaultStripeAccountCountry)
		if err != nil {
			return ente.CheckoutSession{}, err
		}
		user, err := c.UserRepo.Get(userID)
		if err != nil {
			return ente.CheckoutSession{}, stacktrace.Propagate(err, "")
		}
		params.CustomerEmail = new(user.Email)
	}

	s, err := stripeClient.V1CheckoutSessions.Create(ctx, params)
	if err != nil {
		return ente.CheckoutSession{}, stacktrace.Propagate(err, "")
	}
	if s.URL == "" {
		return ente.CheckoutSession{}, stacktrace.NewError("stripe checkout session %s missing url", s.ID)
	}
	return ente.CheckoutSession{ID: s.ID, URL: s.URL}, nil
}

func (c *StripeController) GetVerifiedSubscription(userID int64, sessionID string) (ente.Subscription, error) {
	ctx, cancel := newStripeContext()
	defer cancel()
	return c.getVerifiedSubscription(ctx, userID, sessionID)
}

func (c *StripeController) getVerifiedSubscription(ctx context.Context, userID int64, sessionID string) (ente.Subscription, error) {
	var stripeSubscription stripe.Subscription
	var err error
	if sessionID != "" {
		log.Info("Received session ID: " + sessionID)
		stripeSubscription, err = c.getStripeSubscriptionFromSession(ctx, userID, sessionID)
	} else {
		log.Info("Did not receive a session ID")
		stripeSubscription, err = c.getUserStripeSubscription(ctx, userID)
	}
	if err != nil {
		return ente.Subscription{}, stacktrace.Propagate(err, "")
	}
	log.Info("Received stripe subscription with ID: " + stripeSubscription.ID)
	subscription, err := c.getEnteSubscriptionFromStripeSubscription(userID, stripeSubscription)
	if err != nil {
		return ente.Subscription{}, stacktrace.Propagate(err, "")
	}
	log.Info("Returning ente subscription with ID: " + strconv.FormatInt(subscription.ID, 10))
	return subscription, nil
}

func (c *StripeController) HandleUSNotification(payload []byte, header string) error {
	event, err := webhook.ConstructEvent(payload, header, viper.GetString("stripe.us.webhook-secret"))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	return c.handleWebhookEvent(event, ente.StripeUS)
}

func (c *StripeController) HandleINNotification(payload []byte, header string) error {
	event, err := webhook.ConstructEvent(payload, header, viper.GetString("stripe.in.webhook-secret"))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	return c.handleWebhookEvent(event, ente.StripeIN)
}

func (c *StripeController) handleWebhookEvent(event stripe.Event, country ente.StripeAccountCountry) error {
	handler := c.findHandlerForEvent(event)
	if handler == nil {
		log.Error("Received an unexpected webhook from stripe:", event.Type)
		return nil
	}
	if event.Data == nil {
		return stacktrace.NewError("missing event data for stripe event %s", event.ID)
	}
	ctx, cancel := newStripeContext()
	defer cancel()
	eventLog, err := handler(ctx, event, country)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if eventLog.UserID == 0 {
		// Out-of-order events may have no user. Offer events are logged by
		// StorageBonusRepo instead.
		return nil
	}
	err = c.BillingRepo.LogStripePush(eventLog)
	return stacktrace.Propagate(err, "")
}

func (c *StripeController) findHandlerForEvent(event stripe.Event) func(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	switch event.Type {
	case "checkout.session.completed":
		return c.handleCheckoutSessionCompleted
	case "customer.subscription.updated":
		return c.handleCustomerSubscriptionUpdated
	case "customer.subscription.deleted":
		return c.handleCustomerSubscriptionDeleted
	case "invoice.paid":
		return c.handleInvoicePaid
	case "payment_intent.payment_failed":
		return c.handlePaymentIntentFailed
	default:
		return nil
	}
}

func (c *StripeController) handleCheckoutSessionCompleted(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	var session stripe.CheckoutSession
	if err := json.Unmarshal(event.Data.Raw, &session); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	if session.ClientReferenceID != "" { // via payments.ente.com, where we inserted the userID
		userID, _ := strconv.ParseInt(session.ClientReferenceID, 10, 64)
		newSubscription, err := c.getVerifiedSubscription(ctx, userID, session.ID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
		stripeSubscription, err := c.getStripeSubscriptionFromSession(ctx, userID, session.ID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
		currentSubscription, err := c.BillingRepo.GetUserSubscription(userID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
		if currentSubscription.ExpiryTime >= newSubscription.ExpiryTime &&
			currentSubscription.ProductID != ente.FreePlanProductID {
			if currentSubscription.PaymentProvider != newSubscription.PaymentProvider ||
				currentSubscription.OriginalTransactionID != newSubscription.OriginalTransactionID ||
				currentSubscription.ProductID != newSubscription.ProductID {
				c.notifySkippedPaidStripeSubscriptionReplacement(userID, currentSubscription, newSubscription)
			}
			log.Warn("Webhook is reporting an outdated purchase that was already verified stripeSubscription:", stripeSubscription.ID)
			return ente.StripeEventLog{UserID: userID, StripeSubscription: stripeSubscription, Event: event}, nil
		}
		isUpgradingFromFreePlan := currentSubscription.ProductID == ente.FreePlanProductID
		if isUpgradingFromFreePlan {
			newSubscription.UpgradedAt = timeUtil.Microseconds()
		}
		err = c.BillingRepo.ReplaceSubscription(
			currentSubscription.ID,
			newSubscription,
		)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
		if isUpgradingFromFreePlan {
			go func() {
				cur := currency.MustParseISO(string(session.Currency))
				amount := fmt.Sprintf("%v%v", currency.Symbol(cur), float64(session.AmountTotal)/float64(100))
				c.DiscordController.NotifyNewSub(userID, "stripe", amount)
			}()
			go c.EmailNotificationCtrl.EnqueueFirstPaymentMails(newSubscription, newSubscription.UpgradedAt)
		}
		return ente.StripeEventLog{UserID: userID, StripeSubscription: stripeSubscription, Event: event}, nil
	} else {
		if session.CustomerDetails == nil {
			return ente.StripeEventLog{}, stacktrace.NewError("missing customer details on checkout session %s", session.ID)
		}
		priceID, err := c.getPriceIDFromSession(ctx, session.ID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
		email := session.CustomerDetails.Email
		err = c.OfferController.ApplyOffer(email, priceID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
	}
	return ente.StripeEventLog{}, nil
}

func (c *StripeController) handleCustomerSubscriptionUpdated(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	var stripeSubscription stripe.Subscription
	if err := json.Unmarshal(event.Data.Raw, &stripeSubscription); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	currentSubscription, err := c.BillingRepo.GetSubscriptionForTransaction(stripeSubscription.ID, ente.Stripe)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			log.Warn("Webhook is reporting an event for un-verified subscription stripeSubscriptionID:", stripeSubscription.ID)
			return ente.StripeEventLog{}, nil
		}
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	userID := currentSubscription.UserID
	newSubscription, err := c.getEnteSubscriptionFromStripeSubscription(userID, stripeSubscription)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	// Other events update subscription state when the product is unchanged.
	if currentSubscription.ProductID != newSubscription.ProductID {
		if err := c.BillingRepo.ReplaceSubscription(currentSubscription.ID, newSubscription); err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "failed to update subscription from Stripe webhook")
		}
	}

	fullStripeSub, err := c.getStripeSubscriptionWithPaymentMethod(ctx, currentSubscription)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	defaultPaymentMethodType := getSubscriptionPaymentMethodType(fullStripeSub)

	if stripeSubscription.Status == stripe.SubscriptionStatusPastDue &&
		!usesAllowIncompleteSubscriptionUpdate(defaultPaymentMethodType) {
		// Subscription updates that do not use allow_incomplete surface failures
		// via customer.subscription.updated. SEPA and UPI are handled within
		// handlePaymentIntentFailed to avoid duplicate on-hold emails.
		err = c.sendAccountOnHoldEmail(userID)
		if err != nil {
			return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
		}
	}

	return ente.StripeEventLog{UserID: userID, StripeSubscription: stripeSubscription, Event: event}, nil
}

func (c *StripeController) handleCustomerSubscriptionDeleted(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	var stripeSubscription stripe.Subscription
	if err := json.Unmarshal(event.Data.Raw, &stripeSubscription); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	if stripeSubscription.ID == "" || stripeSubscription.Status != stripe.SubscriptionStatusCanceled {
		log.WithFields(log.Fields{
			"subscription_id": stripeSubscription.ID,
			"status":          stripeSubscription.Status,
		}).Warn("Ignoring customer.subscription.deleted webhook without canceled status")
		return ente.StripeEventLog{}, nil
	}
	stripeClient, err := c.getStripeClient(country)
	if err != nil {
		return ente.StripeEventLog{}, err
	}
	if err := c.voidUnpaidSubscriptionInvoices(ctx, stripeClient, stripeSubscription.ID); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	currentSubscription, err := c.BillingRepo.GetSubscriptionForTransaction(stripeSubscription.ID, ente.Stripe)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			log.Warn("Webhook is reporting a deleted event for un-verified subscription stripeSubscriptionID:", stripeSubscription.ID)
			return ente.StripeEventLog{}, nil
		}
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	if err := c.BillingRepo.UpdateSubscriptionCancellationStatusForTransaction(stripeSubscription.ID, ente.Stripe, true); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	return ente.StripeEventLog{UserID: currentSubscription.UserID, StripeSubscription: stripeSubscription, Event: event}, nil
}

func (c *StripeController) handleInvoicePaid(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	var invoice stripe.Invoice
	if err := json.Unmarshal(event.Data.Raw, &invoice); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	stripeSubscriptionID := stripeInvoiceSubscriptionID(invoice)
	if stripeSubscriptionID == "" {
		log.Warn("Ignoring invoice.paid webhook without subscription ID:", invoice.ID)
		return ente.StripeEventLog{}, nil
	}
	currentSubscription, err := c.BillingRepo.GetSubscriptionForTransaction(stripeSubscriptionID, ente.Stripe)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			if invoice.BillingReason != stripe.InvoiceBillingReasonSubscriptionCreate {
				customerID := ""
				if invoice.Customer != nil {
					customerID = invoice.Customer.ID
				}
				c.notifyIgnoredPaidStripeWebhook(string(event.Type), country, stripeSubscriptionID, customerID)
			}
			log.Warn("Webhook is reporting an event for un-verified subscription stripeSubscriptionID:", stripeSubscriptionID)
			return ente.StripeEventLog{}, nil
		}
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	userID := currentSubscription.UserID
	stripeClient, err := c.getStripeClient(currentSubscription.Attributes.StripeAccountCountry)
	if err != nil {
		return ente.StripeEventLog{}, err
	}

	stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, stripeSubscriptionID, nil)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	periodEnd, ok := stripeSubscriptionCurrentPeriodEnd(*stripeSubscription)
	if !ok {
		return ente.StripeEventLog{}, stacktrace.NewError("missing current_period_end on stripe subscription %s", stripeSubscription.ID)
	}
	newExpiryTime := periodEnd * 1000 * 1000
	if currentSubscription.ExpiryTime == newExpiryTime {
		log.Warn("Webhook is reporting an outdated purchase that was already verified stripeSubscriptionID:", stripeSubscription.ID)
		return ente.StripeEventLog{UserID: userID, StripeSubscription: *stripeSubscription, Event: event}, nil
	}
	err = c.BillingRepo.UpdateSubscriptionExpiryTime(
		currentSubscription.ID, newExpiryTime)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	return ente.StripeEventLog{UserID: userID, StripeSubscription: *stripeSubscription, Event: event}, nil
}

// SEPA and UPI failures are handled here because their updates use
// allow_incomplete.
func (c *StripeController) handlePaymentIntentFailed(ctx context.Context, event stripe.Event, country ente.StripeAccountCountry) (ente.StripeEventLog, error) {
	var paymentIntent stripe.PaymentIntent
	if err := json.Unmarshal(event.Data.Raw, &paymentIntent); err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	paymentMethodType := getPaymentIntentErrorPaymentMethodType(paymentIntent)
	if !usesAllowIncompleteSubscriptionUpdate(paymentMethodType) {
		log.Info("Ignoring payment intent failed event for payment method handled synchronously")
		return ente.StripeEventLog{}, nil
	}

	stripeClient, err := c.getStripeClient(country)
	if err != nil {
		return ente.StripeEventLog{}, err
	}
	invoiceID, err := resolvePaymentIntentInvoiceID(ctx, stripeClient, paymentIntent.ID)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	if invoiceID == "" {
		log.Info("Ignoring payment intent failed event without associated invoice:", paymentIntent.ID)
		return ente.StripeEventLog{}, nil
	}
	invoice, err := stripeClient.V1Invoices.Retrieve(ctx, invoiceID, nil)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	stripeSubscriptionID := stripeInvoiceSubscriptionID(*invoice)
	if stripeSubscriptionID == "" {
		log.Info("Ignoring payment intent failed event for invoice without subscription:", invoiceID)
		return ente.StripeEventLog{}, nil
	}

	currentSubscription, err := c.BillingRepo.GetSubscriptionForTransaction(stripeSubscriptionID, ente.Stripe)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			log.Warn("Webhook is reporting an event for un-verified subscription stripeSubscriptionID:", stripeSubscriptionID)
		}
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}
	userID := currentSubscription.UserID

	stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, stripeSubscriptionID, nil)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	if isPaidStripeInvoice(invoice) {
		log.Info("Ignoring stale payment intent failed event for paid invoice:", invoiceID)
		return ente.StripeEventLog{UserID: userID, StripeSubscription: *stripeSubscription, Event: event}, nil
	}

	if stripeSubscription.Items == nil || len(stripeSubscription.Items.Data) == 0 || stripeSubscription.Items.Data[0].Price == nil {
		return ente.StripeEventLog{}, stacktrace.NewError("missing subscription item price on stripe subscription %s", stripeSubscription.ID)
	}
	productID := stripeSubscription.Items.Data[0].Price.ID
	if currentSubscription.ProductID != productID {
		log.Warn("Webhook is reporting un-verified subscription update", stripeSubscription.ID, "invoiceID:", invoiceID)
		return ente.StripeEventLog{UserID: userID, StripeSubscription: *stripeSubscription, Event: event}, nil
	}
	newExpiryTime := time.Now().UnixMicro()
	err = c.BillingRepo.UpdateSubscriptionExpiryTime(
		currentSubscription.ID, newExpiryTime)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	err = c.BillingRepo.UpdateSubscriptionCancellationStatus(userID, true)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	err = c.sendAccountOnHoldEmail(userID)
	if err != nil {
		return ente.StripeEventLog{}, stacktrace.Propagate(err, "")
	}

	return ente.StripeEventLog{UserID: userID, StripeSubscription: *stripeSubscription, Event: event}, nil
}

func (c *StripeController) UpdateSubscription(stripeID string, userID int64) (ente.SubscriptionUpdateResponse, error) {
	ctx, cancel := newStripeContext()
	defer cancel()
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
	}
	newPlan, newStripeAccountCountry, err := c.getPlanAndAccount(stripeID)
	if err != nil {
		return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
	}
	if subscription.PaymentProvider != ente.Stripe || subscription.ProductID == stripeID || subscription.Attributes.StripeAccountCountry != newStripeAccountCountry {
		return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(ente.ErrBadRequest, "")
	}
	if newPlan.Storage < subscription.Storage {
		canDowngrade, canDowngradeErr := c.CommonBillCtrl.CanDowngradeToGivenStorage(newPlan.Storage, userID)
		if canDowngradeErr != nil {
			return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(canDowngradeErr, "")
		}
		if !canDowngrade {
			return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(ente.ErrCannotDowngrade, "")
		}
		log.Info("Usage is good")

	}
	stripeSubscription, err := c.getStripeSubscriptionWithPaymentMethod(ctx, subscription)
	if err != nil {
		return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
	}
	if stripeSubscription.Items == nil || len(stripeSubscription.Items.Data) == 0 {
		return ente.SubscriptionUpdateResponse{}, stacktrace.NewError("missing subscription items on stripe subscription %s", stripeSubscription.ID)
	}
	defaultPaymentMethodType := getSubscriptionPaymentMethodType(stripeSubscription)
	var paymentBehavior string
	if usesAllowIncompleteSubscriptionUpdate(defaultPaymentMethodType) {
		paymentBehavior = subscriptionPaymentBehaviorAllowIncomplete
	} else {
		paymentBehavior = subscriptionPaymentBehaviorPendingIfIncomplete
	}
	params := &stripe.SubscriptionUpdateParams{
		ProrationBehavior: new(subscriptionProrationBehaviorAlwaysInvoice),
		Items: []*stripe.SubscriptionUpdateItemParams{
			{
				ID:    new(stripeSubscription.Items.Data[0].ID),
				Price: new(stripeID),
			},
		},
		PaymentBehavior: new(paymentBehavior),
	}
	params.AddExpand("latest_invoice.payments")
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return ente.SubscriptionUpdateResponse{}, err
	}
	newStripeSubscription, err := stripeClient.V1Subscriptions.Update(ctx, subscription.OriginalTransactionID, params)
	if err != nil {
		var stripeError *stripe.Error
		if errors.As(err, &stripeError) && stripeError.Type == stripe.ErrorTypeCard {
			return ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, nil
		}
		return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
	}
	if paymentBehavior == subscriptionPaymentBehaviorPendingIfIncomplete {
		if newStripeSubscription.PendingUpdate != nil {
			paymentIntent, err := resolveInvoicePaymentIntent(ctx, stripeClient, newStripeSubscription.LatestInvoice)
			if err != nil {
				return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
			}
			if paymentIntent == nil {
				return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(ente.ErrBadRequest, "")
			}
			switch paymentIntent.Status {
			case stripe.PaymentIntentStatusRequiresAction:
				return ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: paymentIntent.ClientSecret}, nil
			case stripe.PaymentIntentStatusRequiresPaymentMethod:
				inv := newStripeSubscription.LatestInvoice
				if _, voidErr := stripeClient.V1Invoices.VoidInvoice(ctx, inv.ID, nil); voidErr != nil {
					log.WithError(voidErr).WithField("invoice_id", inv.ID).Warn("Failed to void incomplete subscription update invoice")
				}
				return ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, nil
			}
			return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(ente.ErrBadRequest, "")
		}
	} else if newStripeSubscription.LatestInvoice != nil && newStripeSubscription.LatestInvoice.Status != stripe.InvoiceStatusPaid {
		paymentIntent, err := resolveInvoicePaymentIntent(ctx, stripeClient, newStripeSubscription.LatestInvoice)
		if err != nil {
			return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(err, "")
		}
		if paymentIntent != nil {
			switch paymentIntent.Status {
			case stripe.PaymentIntentStatusRequiresAction:
				return ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: paymentIntent.ClientSecret}, nil
			case stripe.PaymentIntentStatusRequiresPaymentMethod:
				return ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, nil
			case stripe.PaymentIntentStatusProcessing:
				return ente.SubscriptionUpdateResponse{Status: "success"}, nil
			case stripe.PaymentIntentStatusSucceeded:
				return ente.SubscriptionUpdateResponse{Status: "success"}, nil
			default:
				return ente.SubscriptionUpdateResponse{}, stacktrace.Propagate(ente.ErrBadRequest, "")
			}
		}
	}
	return ente.SubscriptionUpdateResponse{Status: "success"}, nil
}

func (c *StripeController) UpdateSubscriptionCancellationStatus(userID int64, shouldCancel bool) (ente.Subscription, error) {
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return ente.Subscription{}, stacktrace.Propagate(err, "")
	}
	if subscription.PaymentProvider != ente.Stripe {
		return ente.Subscription{}, stacktrace.Propagate(ente.ErrBadRequest, "")
	}

	if subscription.Attributes.IsCancelled == shouldCancel {
		return subscription, nil
	}

	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return ente.Subscription{}, err
	}
	ctx, cancel := newStripeContext()
	defer cancel()
	params := &stripe.SubscriptionUpdateParams{
		CancelAtPeriodEnd: new(shouldCancel),
	}
	_, err = stripeClient.V1Subscriptions.Update(ctx, subscription.OriginalTransactionID, params)
	if err != nil {
		return ente.Subscription{}, c.handleStripeError(err, userID, "UpdateSubscriptionCancellationStatus")
	}
	if shouldCancel {
		err = c.CommonBillCtrl.OnSubscriptionCancelled(userID)
	} else {
		err = c.BillingRepo.UpdateSubscriptionCancellationStatus(userID, false)
	}
	if err != nil {
		return ente.Subscription{}, stacktrace.Propagate(err, "")
	}
	subscription.Attributes.IsCancelled = shouldCancel
	return subscription, nil
}

func (c *StripeController) GetStripeCustomerPortal(userID int64, redirectRootURL string) (string, error) {
	ctx, cancel := newStripeContext()
	defer cancel()
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if subscription.PaymentProvider != ente.Stripe {
		return "", stacktrace.Propagate(ente.ErrBadRequest, "")
	}
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return "", err
	}
	if !billing.IsActivePaidPlan(subscription) && subscription.OriginalTransactionID != "" {
		stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, subscription.OriginalTransactionID, nil)
		if err != nil {
			return "", c.handleStripeError(err, userID, "GetStripeCustomerPortal")
		}
		if stripeSubscription.Status == stripe.SubscriptionStatusCanceled {
			if err := c.voidUnpaidSubscriptionInvoices(ctx, stripeClient, stripeSubscription.ID); err != nil {
				return "", stacktrace.Propagate(err, "")
			}
			if err := c.BillingRepo.UpdateSubscriptionCancellationStatusForTransaction(stripeSubscription.ID, ente.Stripe, true); err != nil {
				return "", stacktrace.Propagate(err, "")
			}
		}
	}

	params := &stripe.BillingPortalSessionCreateParams{
		Customer:  new(subscription.Attributes.CustomerID),
		ReturnURL: new(redirectRootURL),
	}
	ps, err := stripeClient.V1BillingPortalSessions.Create(ctx, params)
	if err != nil {
		return "", c.handleStripeError(err, userID, "GetStripeCustomerPortal")
	}
	return ps.URL, nil
}

func (c *StripeController) getStripeSubscriptionWithPaymentMethod(ctx context.Context, subscription ente.Subscription) (stripe.Subscription, error) {
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return stripe.Subscription{}, err
	}
	params := &stripe.SubscriptionRetrieveParams{}
	params.AddExpand("default_payment_method")
	params.AddExpand("default_source")
	params.AddExpand("customer.invoice_settings.default_payment_method")
	params.AddExpand("customer.default_source")
	stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, subscription.OriginalTransactionID, params)
	if err != nil {
		return stripe.Subscription{}, stacktrace.Propagate(err, "")
	}
	return *stripeSubscription, nil
}

func (c *StripeController) sendAccountOnHoldEmail(userID int64) error {
	user, err := c.UserRepo.Get(userID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	err = email.SendTemplatedEmail([]string{user.Email}, "ente", "support@ente.com",
		ente.AccountOnHoldEmailSubject, ente.OnHoldTemplate, map[string]any{
			"PaymentProvider": "Stripe",
		}, nil)
	return err
}

func (c *StripeController) notifyIgnoredPaidStripeWebhook(eventType string, country ente.StripeAccountCountry, stripeSubscriptionID string, customerID string) {
	message := fmt.Sprintf(
		"Paid Stripe webhook `%s` for unknown subscription `%s` on `%s` account (customer `%s`) was acknowledged with 2xx and no subscription row was updated.",
		eventType,
		stripeSubscriptionID,
		country,
		customerID,
	)
	c.DiscordController.NotifyThrottled(message, 30*time.Minute)
}

func (c *StripeController) notifySkippedPaidStripeSubscriptionReplacement(userID int64, currentSubscription ente.Subscription, newSubscription ente.Subscription) {
	message := fmt.Sprintf(
		"Paid Stripe checkout for user `%d` was acknowledged with 2xx but subscription replacement was skipped. Current: provider=`%s` txn=`%s` product=`%s` expiry=`%d`; incoming: provider=`%s` txn=`%s` product=`%s` expiry=`%d`.",
		userID,
		currentSubscription.PaymentProvider,
		currentSubscription.OriginalTransactionID,
		currentSubscription.ProductID,
		currentSubscription.ExpiryTime,
		newSubscription.PaymentProvider,
		newSubscription.OriginalTransactionID,
		newSubscription.ProductID,
		newSubscription.ExpiryTime,
	)
	c.DiscordController.NotifyThrottled(message, 30*time.Minute)
}

func (c *StripeController) getStripeSubscriptionFromSession(ctx context.Context, userID int64, checkoutSessionID string) (stripe.Subscription, error) {
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return stripe.Subscription{}, stacktrace.Propagate(err, "")
	}
	var stripeClient *stripe.Client
	if subscription.PaymentProvider == ente.Stripe {
		stripeClient, err = c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	} else {
		stripeClient, err = c.getStripeClient(ente.DefaultStripeAccountCountry)
	}
	if err != nil {
		return stripe.Subscription{}, err
	}
	params := &stripe.CheckoutSessionRetrieveParams{}
	params.AddExpand("subscription")
	checkoutSession, err := stripeClient.V1CheckoutSessions.Retrieve(ctx, checkoutSessionID, params)
	if err != nil {
		return stripe.Subscription{}, stacktrace.Propagate(err, "")
	}
	if checkoutSession.ClientReferenceID != strconv.FormatInt(userID, 10) {
		return stripe.Subscription{}, stacktrace.Propagate(ente.ErrPermissionDenied, "")
	}
	if checkoutSession.Subscription == nil || checkoutSession.Subscription.Status != stripe.SubscriptionStatusActive {
		return stripe.Subscription{}, stacktrace.Propagate(&stripe.InvalidRequestError{}, "")
	}
	return *checkoutSession.Subscription, nil
}

func (c *StripeController) getPriceIDFromSession(ctx context.Context, sessionID string) (string, error) {
	stripeClient, err := c.getStripeClient(ente.DefaultStripeAccountCountry)
	if err != nil {
		return "", err
	}
	params := &stripe.CheckoutSessionListLineItemsParams{
		Session: new(sessionID),
	}
	params.AddExpand("data.price")
	for item, err := range stripeClient.V1CheckoutSessions.ListLineItems(ctx, params).All(ctx) {
		if err != nil {
			return "", stacktrace.Propagate(err, "")
		}
		if item.Price != nil {
			return item.Price.ID, nil
		}
	}
	return "", stacktrace.Propagate(ente.ErrNotFound, "")
}

func (c *StripeController) getUserStripeSubscription(ctx context.Context, userID int64) (stripe.Subscription, error) {
	subscription, err := c.BillingRepo.GetUserSubscription(userID)
	if err != nil {
		return stripe.Subscription{}, stacktrace.Propagate(err, "")
	}
	if subscription.PaymentProvider != ente.Stripe {
		return stripe.Subscription{}, stacktrace.Propagate(ente.ErrCannotSwitchPaymentProvider, "")
	}
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return stripe.Subscription{}, err
	}
	stripeSubscription, err := stripeClient.V1Subscriptions.Retrieve(ctx, subscription.OriginalTransactionID, nil)
	if err != nil {
		return stripe.Subscription{}, stacktrace.Propagate(err, "")
	}
	return *stripeSubscription, nil
}

func (c *StripeController) getPlanAndAccount(stripeID string) (ente.BillingPlan, ente.StripeAccountCountry, error) {
	for stripeAccountCountry, billingPlansCountryWise := range c.BillingPlansPerAccount {
		for _, plans := range billingPlansCountryWise {
			for _, plan := range plans {
				if plan.StripeID == stripeID {
					return plan, stripeAccountCountry, nil
				}
			}
		}
	}
	return ente.BillingPlan{}, "", stacktrace.Propagate(ente.ErrNotFound, "")
}

func (c *StripeController) getEnteSubscriptionFromStripeSubscription(userID int64, stripeSubscription stripe.Subscription) (ente.Subscription, error) {
	if stripeSubscription.Items == nil || len(stripeSubscription.Items.Data) == 0 || stripeSubscription.Items.Data[0].Price == nil {
		return ente.Subscription{}, stacktrace.NewError("missing subscription item price on stripe subscription %s", stripeSubscription.ID)
	}
	if stripeSubscription.Customer == nil {
		return ente.Subscription{}, stacktrace.NewError("missing customer on stripe subscription %s", stripeSubscription.ID)
	}
	periodEnd, ok := stripeSubscriptionCurrentPeriodEnd(stripeSubscription)
	if !ok {
		return ente.Subscription{}, stacktrace.NewError("missing current_period_end on stripe subscription %s", stripeSubscription.ID)
	}
	productID := stripeSubscription.Items.Data[0].Price.ID
	plan, stripeAccountCountry, err := c.getPlanAndAccount(productID)
	if err != nil {
		return ente.Subscription{}, stacktrace.Propagate(err, "")
	}
	s := ente.Subscription{
		UserID:                userID,
		PaymentProvider:       ente.Stripe,
		ProductID:             productID,
		Storage:               plan.Storage,
		Attributes:            ente.SubscriptionAttributes{CustomerID: stripeSubscription.Customer.ID, IsCancelled: false, StripeAccountCountry: stripeAccountCountry},
		OriginalTransactionID: stripeSubscription.ID,
		ExpiryTime:            periodEnd * 1000 * 1000,
	}
	return s, nil
}

func (c *StripeController) UpdateBillingEmail(subscription ente.Subscription, newEmail string) error {
	ctx, cancel := newStripeContext()
	defer cancel()
	params := &stripe.CustomerUpdateParams{Email: &newEmail}
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return err
	}
	_, err = stripeClient.V1Customers.Update(
		ctx,
		subscription.Attributes.CustomerID,
		params,
	)
	if err != nil {
		return stacktrace.Propagate(err, "failed to update stripe customer emailID")
	}
	return nil
}

func newStripeContext() (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), stripeRequestTimeout)
}

func isStripeResourceMissing(err error) bool {
	var stripeErr *stripe.Error
	return errors.As(err, &stripeErr) &&
		stripeErr.Type == stripe.ErrorTypeInvalidRequest &&
		stripeErr.Code == stripe.ErrorCodeResourceMissing
}

func isStripeSubscriptionAlreadyInactive(ctx context.Context, stripeClient *stripe.Client, subscriptionID string, cancelErr error) (bool, *stripe.Error) {
	var stripeError *stripe.Error
	if !errors.As(cancelErr, &stripeError) {
		return false, nil
	}
	if isStripeResourceMissing(cancelErr) {
		return true, stripeError
	}
	if stripeError.HTTPStatusCode == http.StatusBadRequest && stripeError.Type == stripe.ErrorTypeInvalidRequest {
		refreshed, getErr := stripeClient.V1Subscriptions.Retrieve(ctx, subscriptionID, nil)
		if getErr == nil {
			return refreshed.Status == stripe.SubscriptionStatusCanceled ||
				refreshed.Status == stripe.SubscriptionStatusIncompleteExpired, stripeError
		}
		if isStripeResourceMissing(getErr) {
			return true, stripeError
		}
	}
	return false, stripeError
}

func (c *StripeController) CancelSubAndDeleteCustomer(subscription ente.Subscription, logger *log.Entry) error {
	ctx, cancel := newStripeContext()
	defer cancel()
	stripeClient, err := c.getStripeClient(subscription.Attributes.StripeAccountCountry)
	if err != nil {
		return err
	}
	if !subscription.Attributes.IsCancelled {
		if subscription.OriginalTransactionID == "" {
			return stacktrace.NewError("missing stripe subscription id for user %d", subscription.UserID)
		}
		logger.Info("cancelling sub with prorated refund")
		_, err := stripeClient.V1Subscriptions.Cancel(ctx, subscription.OriginalTransactionID, &stripe.SubscriptionCancelParams{
			Prorate: new(true),
		})
		if err != nil {
			alreadyInactive, stripeError := isStripeSubscriptionAlreadyInactive(ctx, stripeClient, subscription.OriginalTransactionID, err)
			if stripeError != nil {
				errorMsg := fmt.Sprintf("subscription cancel failed msg=%s for userID=%d, code=%s", stripeError.Msg, subscription.UserID, stripeError.Code)
				if alreadyInactive {
					logger.Warn(errorMsg)
				} else {
					logger.Error(errorMsg)
					if c.DiscordController != nil {
						c.DiscordController.Notify(errorMsg)
					}
				}
			}
			if !alreadyInactive {
				return stacktrace.Propagate(err, "")
			}
			if err := c.BillingRepo.UpdateSubscriptionCancellationStatus(subscription.UserID, true); err != nil {
				return stacktrace.Propagate(err, "")
			}
		} else {
			err = c.CommonBillCtrl.OnSubscriptionCancelled(subscription.UserID)
			if err != nil {
				return stacktrace.Propagate(err, "")
			}
		}
	}
	if subscription.Attributes.CustomerID == "" {
		return nil
	}
	logger.Info("deleting customer from stripe")
	_, err = stripeClient.V1Customers.Delete(
		ctx,
		subscription.Attributes.CustomerID,
		nil,
	)
	if err != nil {
		if isStripeResourceMissing(err) {
			return nil
		}
		return stacktrace.Propagate(err, "failed to delete customer %s", subscription.Attributes.CustomerID)
	}
	return nil
}

func getSubscriptionPaymentMethodType(stripeSubscription stripe.Subscription) stripe.PaymentMethodType {
	if stripeSubscription.DefaultPaymentMethod == nil {
		if stripeSubscription.DefaultSource != nil &&
			stripeSubscription.DefaultSource.Type == stripe.PaymentSourceTypeCard {
			return stripe.PaymentMethodTypeCard
		}
		if stripeSubscription.Customer != nil {
			if stripeSubscription.Customer.InvoiceSettings != nil &&
				stripeSubscription.Customer.InvoiceSettings.DefaultPaymentMethod != nil {
				return stripeSubscription.Customer.InvoiceSettings.DefaultPaymentMethod.Type
			}
			if stripeSubscription.Customer.DefaultSource != nil &&
				stripeSubscription.Customer.DefaultSource.Type == stripe.PaymentSourceTypeCard {
				return stripe.PaymentMethodTypeCard
			}
		}
		log.Info("No default payment method found on subscription or customer")
		return ""
	}
	return stripeSubscription.DefaultPaymentMethod.Type
}

func usesAllowIncompleteSubscriptionUpdate(paymentMethodType stripe.PaymentMethodType) bool {
	return paymentMethodType == stripe.PaymentMethodTypeSEPADebit || paymentMethodType == stripe.PaymentMethodTypeUpi
}

func isPaidStripeInvoice(invoice *stripe.Invoice) bool {
	return invoice != nil && invoice.Status == stripe.InvoiceStatusPaid
}

func stripeInvoiceSubscriptionID(invoice stripe.Invoice) string {
	if invoice.Parent != nil &&
		invoice.Parent.SubscriptionDetails != nil &&
		invoice.Parent.SubscriptionDetails.Subscription != nil {
		return invoice.Parent.SubscriptionDetails.Subscription.ID
	}
	return ""
}

func stripeSubscriptionCurrentPeriodEnd(sub stripe.Subscription) (int64, bool) {
	if sub.Items != nil && len(sub.Items.Data) > 0 && sub.Items.Data[0].CurrentPeriodEnd > 0 {
		return sub.Items.Data[0].CurrentPeriodEnd, true
	}
	return 0, false
}

type invoicePaymentPicker struct {
	firstOpen          string
	defaultNonCanceled string
	firstNonCanceled   string
	fallback           string
}

func (p *invoicePaymentPicker) add(ip *stripe.InvoicePayment, id string) bool {
	if ip == nil || id == "" {
		return false
	}
	if ip.IsDefault && ip.Status == "open" {
		p.firstOpen = id
		return true
	}
	if ip.Status == "open" && p.firstOpen == "" {
		p.firstOpen = id
	}
	if ip.Status != "canceled" {
		if ip.IsDefault && p.defaultNonCanceled == "" {
			p.defaultNonCanceled = id
		}
		if p.firstNonCanceled == "" {
			p.firstNonCanceled = id
		}
	}
	if p.fallback == "" {
		p.fallback = id
	}
	return false
}

func (p *invoicePaymentPicker) pick() string {
	if p.firstOpen != "" {
		return p.firstOpen
	}
	if p.defaultNonCanceled != "" {
		return p.defaultNonCanceled
	}
	if p.firstNonCanceled != "" {
		return p.firstNonCanceled
	}
	return p.fallback
}

func invoicePaymentIntentID(ip *stripe.InvoicePayment) string {
	if ip == nil || ip.Payment == nil || ip.Payment.PaymentIntent == nil {
		return ""
	}
	return ip.Payment.PaymentIntent.ID
}

func resolvePaymentIntentInvoiceID(ctx context.Context, stripeClient *stripe.Client, paymentIntentID string) (string, error) {
	if paymentIntentID == "" {
		return "", nil
	}
	params := &stripe.InvoicePaymentListParams{
		Payment: &stripe.InvoicePaymentListPaymentParams{
			Type:          new(string(stripe.InvoicePaymentPaymentTypePaymentIntent)),
			PaymentIntent: new(paymentIntentID),
		},
	}
	var picker invoicePaymentPicker
	for ip, err := range stripeClient.V1InvoicePayments.List(ctx, params).All(ctx) {
		if err != nil {
			return "", stacktrace.Propagate(err, "")
		}
		if ip != nil && ip.Invoice != nil && picker.add(ip, ip.Invoice.ID) {
			break
		}
	}
	return picker.pick(), nil
}

func resolveInvoicePaymentIntent(ctx context.Context, stripeClient *stripe.Client, invoice *stripe.Invoice) (*stripe.PaymentIntent, error) {
	if invoice == nil {
		return nil, nil
	}
	var picker invoicePaymentPicker
	foundDefaultActive := false
	if invoice.Payments != nil {
		for _, ip := range invoice.Payments.Data {
			if picker.add(ip, invoicePaymentIntentID(ip)) {
				foundDefaultActive = true
				break
			}
		}
	}
	piID := picker.pick()
	shouldListPayments := invoice.Payments == nil || (invoice.Payments.HasMore && !foundDefaultActive)
	if shouldListPayments && invoice.ID != "" {
		var listPicker invoicePaymentPicker
		for ip, err := range stripeClient.V1InvoicePayments.List(ctx, &stripe.InvoicePaymentListParams{
			Invoice: new(invoice.ID),
		}).All(ctx) {
			if err != nil {
				return nil, stacktrace.Propagate(err, "")
			}
			if listPicker.add(ip, invoicePaymentIntentID(ip)) {
				break
			}
		}
		if listedID := listPicker.pick(); listedID != "" {
			piID = listedID
		}
	}
	if piID == "" {
		return nil, nil
	}
	pi, err := stripeClient.V1PaymentIntents.Retrieve(ctx, piID, nil)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return pi, nil
}

func isVoidableStripeInvoice(invoice *stripe.Invoice) bool {
	return invoice != nil && invoice.ID != "" && (invoice.Status == stripe.InvoiceStatusOpen || invoice.Status == stripe.InvoiceStatusUncollectible)
}

func voidInvoiceIfUnpaid(ctx context.Context, stripeClient *stripe.Client, invoice *stripe.Invoice) error {
	if !isVoidableStripeInvoice(invoice) {
		return nil
	}
	_, err := stripeClient.V1Invoices.VoidInvoice(ctx, invoice.ID, nil)
	if err == nil {
		log.WithFields(log.Fields{
			"invoice_id":     invoice.ID,
			"invoice_status": invoice.Status,
		}).Info("Voided unpaid Stripe invoice on canceled subscription")
		return nil
	}
	if isStripeResourceMissing(err) {
		return nil
	}
	var stripeErr *stripe.Error
	if errors.As(err, &stripeErr) && stripeErr.Type == stripe.ErrorTypeInvalidRequest {
		refreshed, getErr := stripeClient.V1Invoices.Retrieve(ctx, invoice.ID, nil)
		if getErr == nil && !isVoidableStripeInvoice(refreshed) {
			return nil
		}
	}
	return stacktrace.Propagate(err, "")
}

func (c *StripeController) voidUnpaidSubscriptionInvoices(ctx context.Context, stripeClient *stripe.Client, subscriptionID string) error {
	for _, status := range []stripe.InvoiceStatus{stripe.InvoiceStatusOpen, stripe.InvoiceStatusUncollectible} {
		for inv, err := range stripeClient.V1Invoices.List(ctx, &stripe.InvoiceListParams{
			Subscription: new(subscriptionID),
			Status:       new(string(status)),
		}).All(ctx) {
			if err != nil {
				return stacktrace.Propagate(err, "")
			}
			if err := voidInvoiceIfUnpaid(ctx, stripeClient, inv); err != nil {
				return stacktrace.Propagate(err, "")
			}
		}
	}
	return nil
}

func getPaymentIntentErrorPaymentMethodType(paymentIntent stripe.PaymentIntent) stripe.PaymentMethodType {
	if paymentIntent.LastPaymentError == nil {
		return ""
	}
	if paymentIntent.LastPaymentError.PaymentMethod != nil {
		return paymentIntent.LastPaymentError.PaymentMethod.Type
	}
	if paymentIntent.LastPaymentError.Source != nil &&
		paymentIntent.LastPaymentError.Source.Type == stripe.PaymentSourceTypeCard {
		return stripe.PaymentMethodTypeCard
	}
	return paymentIntent.LastPaymentError.PaymentMethodType
}

func (c *StripeController) handleStripeError(err error, userID int64, context string) error {
	if err == nil {
		return nil
	}

	var stripeError *stripe.Error
	if !errors.As(err, &stripeError) {
		return stacktrace.Propagate(err, "")
	}

	if stripeError.Type == stripe.ErrorTypeInvalidRequest {
		alertMsg := fmt.Sprintf(
			"⚠️ Stripe Invalid Request Error\n"+
				"**Context:** %s\n"+
				"**User ID:** %d\n"+
				"**Error Code:** %s\n"+
				"**Message:** %s\n"+
				"**Status:** %d\n"+
				"**Request ID:** %s",
			context,
			userID,
			stripeError.Code,
			stripeError.Msg,
			stripeError.HTTPStatusCode,
			stripeError.RequestID,
		)
		c.DiscordController.Notify(alertMsg)

		var userMsg string
		switch stripeError.Code {
		case stripe.ErrorCodeResourceMissing:
			userMsg = "The requested resource no longer exists. Please create a new subscription or contact support."
		default:
			if stripeError.Msg != "" {
				userMsg = fmt.Sprintf("Unable to process request: %s", stripeError.Msg)
			} else {
				userMsg = "Unable to process your request. Please contact support if the issue persists."
			}
		}

		return stacktrace.Propagate(ente.NewBadRequestWithMessage(userMsg), "")
	}

	return stacktrace.Propagate(err, "")
}
