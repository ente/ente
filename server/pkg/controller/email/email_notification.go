package email

import (
	"cmp"
	"context"
	"fmt"
	"strconv"
	"strings"

	"github.com/avct/uasurfer"
	"github.com/ente/museum/ente"
	discordCtrl "github.com/ente/museum/pkg/controller/discord"
	"github.com/ente/museum/pkg/controller/lock"
	"github.com/ente/museum/pkg/repo"
	storageBonusRepo "github.com/ente/museum/pkg/repo/storagebonus"
	"github.com/ente/museum/pkg/utils/email"
	"github.com/ente/museum/pkg/utils/time"
	log "github.com/sirupsen/logrus"
	"github.com/spf13/viper"
)

type UserAccessResetter interface {
	ResetUserAccess(ctx context.Context, userID int64, logger *log.Entry) error
}

const (
	welcomePhotosSubject       = "Welcome to Ente Photos"
	welcomeLockerSubject       = "Welcome to Ente Locker"
	welcomeAuthSubject         = "Welcome to Ente Auth"
	checkInSubject             = "Need a hand with Ente %s?"
	firstRenewalTemplateID     = "first_renewal"
	firstRenewalSubject        = "Your Ente plan renews soon"
	payPalPlanEndingTemplateID = "paypal_plan_ending"
	payPalPlanEndingSubject    = "Your Ente plan ends soon"
	onboardingDay              = 24 * time.MicroSecondsInOneHour

	WebAppFirstUploadTemplate    = "web_app_first_upload.html"
	MobileAppFirstUploadTemplate = "mobile_app_first_upload.html"
	FirstUploadEmailSubject      = "Congratulations! 🎉"

	onboardingMailLock      = "onboarding_mail_lock"
	CustomerHelloMailLock   = "customer_hello_mail_lock"
	CustomerHelloSubject    = "Hello from Ente"
	CustomerHelloTemplate   = "customer_hello.html"
	CustomerHelloTemplateID = "customer_hello"

	StorageLimitExceededMailLock   = "storage_limit_exceeded_mail_lock"
	StorageLimitExceededTemplateID = "storage_limit_exceeded"
	StorageLimitExceededTemplate   = "storage_limit_exceeded.html"

	FilesCollectedTemplate   = "files_collected.html"
	FilesCollectedTemplateID = "files_collected"
	FilesCollectedSubject    = "You've got photos!"

	subscriptionUpgradedTemplateID = "subscription_upgraded"
	SubscriptionUpgradedSubject    = "Thank you for choosing Ente!"

	SubscriptionCancelledSubject        = "Good bye (?) from Ente"
	SubscriptionCancelledTemplate       = "subscription_cancelled.html"
	FilesCollectedMuteDurationInMinutes = 10

	StorageLimitExceededSubject = "[Alert] You have exceeded your storage limit"
	ReferralSuccessfulTemplate  = "successful_referral.html"
	ReferralSuccessfulSubject   = "You've earned 10 GB on Ente! 🎁"

	LoginSuccessSubject  = "New login to your Ente account"
	LoginSuccessTemplate = "on_login.html"

	FamilyNudgeSubject    = "Share your Ente Subscription with your Family!"
	FamilyNudgeTemplateID = "family_nudge"
)

var checkInApps = map[string]struct{ name, helpPath string }{
	"check_in_photos": {"Photos", "photos/"},
	"check_in_locker": {"Locker", "locker/"},
	"check_in_auth":   {"Auth", "auth/"},
}

type EmailNotificationController struct {
	EmailQueue                         *repo.EmailQueueRepository
	UserRepo                           *repo.UserRepository
	UsageRepo                          *repo.UsageRepository
	BillingRepo                        *repo.BillingRepository
	StorageBonusRepo                   *storageBonusRepo.Repository
	DiscordController                  *discordCtrl.DiscordController
	LockController                     *lock.LockController
	NotificationHistoryRepo            *repo.NotificationHistoryRepository
	UserAccessResetter                 UserAccessResetter
	SubscriptionSender                 *SubscriptionSender
	isSendingStorageLimitExceededMails bool
}

func (c *EmailNotificationController) EnqueueSignupMails(userID int64, clientPackage string, now int64) {
	if !c.onboardingMailsEnabled() {
		return
	}
	id, subject, useWebCopy := welcomeMail(clientPackage)
	if id == "" {
		return
	}
	checkInID := "check_in_" + strings.TrimPrefix(id, "welcome_")
	if err := c.EmailQueue.Add(userID, checkInID, now+4*onboardingDay); err != nil {
		log.WithError(err).WithField("user_id", userID).Error("Could not queue check-in email")
	}
	c.SubscriptionSender.Send(context.Background(), []int64{userID}, ente.ProductMailsEmailType, id, subject, id+".html",
		map[string]any{"UseWebCopy": useWebCopy})
}

func welcomeMail(clientPackage string) (id, subject string, useWebCopy bool) {
	pkg := clientPackage + "."
	web := strings.HasSuffix(clientPackage, ".web")
	desktop := strings.HasSuffix(clientPackage, ".desktop")
	switch {
	case strings.HasPrefix(pkg, "io.ente.frame."), strings.HasPrefix(pkg, "io.ente.photos."):
		return "welcome_photos", welcomePhotosSubject, web || desktop
	case strings.HasPrefix(pkg, "io.ente.auth."):
		return "welcome_auth", welcomeAuthSubject, web
	case strings.HasPrefix(pkg, "io.ente.locker."):
		return "welcome_locker", welcomeLockerSubject, web || desktop
	default:
		return "", "", false
	}
}

func (c *EmailNotificationController) onboardingMailsEnabled() bool {
	return c != nil && c.EmailQueue != nil && !viper.GetBool("internal.silent") &&
		c.SubscriptionSender.Configured(ente.ProductMailsEmailType)
}

func (c *EmailNotificationController) EnqueueFirstPaymentMails(subscription ente.Subscription, now int64) {
	if !c.onboardingMailsEnabled() || subscription.ExpiryTime <= now || subscription.ProductID == ente.FreePlanProductID {
		return
	}

	userID := subscription.UserID
	if err := c.EmailQueue.Add(userID, CustomerHelloTemplateID, now+7*onboardingDay); err != nil {
		log.WithError(err).WithField("user_id", userID).Error("Could not queue Hello email")
	}
	if err := c.EmailQueue.Add(userID, FamilyNudgeTemplateID, now+15*onboardingDay); err != nil {
		log.WithError(err).WithField("user_id", userID).Error("Could not queue Family email")
	}
	if subscription.PaymentProvider != ente.Paypal {
		if err := c.EmailQueue.Add(userID, firstRenewalTemplateID, subscription.ExpiryTime-repo.RenewalLeadTime); err != nil {
			log.WithError(err).WithField("user_id", userID).Error("Could not queue first renewal email")
		}
	}
	c.sendThankYouMail(userID)
}

func (c *EmailNotificationController) sendThankYouMail(userID int64) {
	lockName := subscriptionUpgradedTemplateID + "_" + strconv.FormatInt(userID, 10)
	if !c.LockController.TryLock(lockName, time.MicrosecondsAfterMinutes(5)) {
		return
	}
	defer c.LockController.ReleaseLock(lockName)

	lastAttempt, err := c.NotificationHistoryRepo.GetLastNotificationTime(userID, subscriptionUpgradedTemplateID)
	if err != nil {
		log.WithError(err).WithField("user_id", userID).Error("Could not check first payment email history")
		return
	}
	if lastAttempt > 0 {
		return
	}

	c.SubscriptionSender.Send(context.Background(), []int64{userID}, ente.ProductMailsEmailType,
		subscriptionUpgradedTemplateID, SubscriptionUpgradedSubject, subscriptionUpgradedTemplateID+".html", nil)
}

func (c *EmailNotificationController) EnqueuePayPalPlanEndingMail(userID, expiryTime int64) {
	if !c.onboardingMailsEnabled() || expiryTime <= time.Microseconds() {
		return
	}
	if err := c.EmailQueue.Add(userID, payPalPlanEndingTemplateID, expiryTime-repo.RenewalLeadTime); err != nil {
		log.WithError(err).WithField("user_id", userID).Error("Could not queue PayPal plan-ending email")
	}
}

func (c *EmailNotificationController) SendOnboardingMails(now int64) {
	if !c.onboardingMailsEnabled() {
		return
	}
	if !c.LockController.TryLock(onboardingMailLock, time.MicrosecondsAfterHours(24)) {
		return
	}
	defer c.LockController.ReleaseLock(onboardingMailLock)

	recipients, err := c.EmailQueue.TakeDue(now)
	if err != nil {
		log.WithError(err).Error("Could not take onboarding emails")
		return
	}
	for batch, users := range recipients {
		id := batch.TemplateID
		template := id + ".html"
		sender := *c.SubscriptionSender
		var subject string
		var data map[string]any
		switch id {
		case CustomerHelloTemplateID:
			sender.From = "vishnu@ente.com"
			subject = CustomerHelloSubject
		case FamilyNudgeTemplateID:
			subject = FamilyNudgeSubject
		case firstRenewalTemplateID:
			subject = firstRenewalSubject
			data = map[string]any{
				"RenewalDate":   formatDate(batch.RenewalDay),
				"BillingPeriod": cmp.Or(batch.BillingPeriod, "billing period"),
			}
		case payPalPlanEndingTemplateID:
			subject = payPalPlanEndingSubject
			data = map[string]any{"ExpiryDate": formatDate(batch.RenewalDay)}
		default:
			app, ok := checkInApps[id]
			if !ok {
				continue
			}
			template = "check_in.html"
			subject = fmt.Sprintf(checkInSubject, app.name)
			data = map[string]any{"App": app.name, "HelpPath": app.helpPath}
		}
		sender.Send(context.Background(), users, ente.ProductMailsEmailType, id, subject, template, data)
	}
}

func (c *EmailNotificationController) OnFirstFileUpload(userID int64, userAgent string) {
	user, err := c.UserRepo.Get(userID)
	if err != nil {
		return
	}
	os := getOSFromUA(userAgent)
	template := WebAppFirstUploadTemplate
	if os == uasurfer.OSAndroid || os == uasurfer.OSiOS {
		template = MobileAppFirstUploadTemplate
	}
	err = email.SendTemplatedEmail([]string{user.Email}, "team@ente.com", "team@ente.com", FirstUploadEmailSubject, template, nil, nil)
	if err != nil {
		log.Error("Error sending first upload email ", err)
	}
}

func getOSFromUA(ua string) uasurfer.OSName {
	return uasurfer.Parse(ua).OS.Name
}

func (c *EmailNotificationController) OnSuccessfulReferral(userID int64) {
	user, err := c.UserRepo.Get(userID)
	if err != nil {
		return
	}
	err = email.SendTemplatedEmail([]string{user.Email}, "team@ente.com", "team@ente.com", ReferralSuccessfulSubject, ReferralSuccessfulTemplate, nil, nil)
	if err != nil {
		log.Error("Error sending first upload email ", err)
	}
}

func (c *EmailNotificationController) OnLinkJoined(ownerID int64, otherUserID int64, role ente.CollectionParticipantRole) {
	user, err := c.UserRepo.Get(ownerID)
	if err != nil {
		return
	}
	otherUser, err := c.UserRepo.Get(otherUserID)
	if err != nil {
		return
	}
	data := map[string]interface{}{
		"OtherUserEmail": otherUser.Email,
		"Role":           role,
	}
	err = email.SendTemplatedEmailV2(
		[]string{user.Email}, "Ente", "team@ente.com",
		fmt.Sprintf("%s has joined your album", otherUser.Email), "base.html", "on_link_joined.html", data, nil)
	if err != nil {
		log.Error("Error sending link joined email ", err)
	}
}

func (c *EmailNotificationController) OnFilesCollected(userID int64) {
	user, err := c.UserRepo.Get(userID)
	if err != nil {
		return
	}
	lastNotificationTime, err := c.NotificationHistoryRepo.GetLastNotificationTime(userID, FilesCollectedTemplateID)
	logger := log.WithFields(log.Fields{
		"user_id": userID,
	})
	if err != nil {
		logger.Error("Could not fetch last notification time", err)
		return
	}
	if lastNotificationTime > time.MicrosecondsAfterMinutes(-FilesCollectedMuteDurationInMinutes) {
		logger.Info("Not notifying user about a collected file")
		return
	}
	lockName := "files_collected_" + strconv.FormatInt(userID, 10)
	lockStatus := c.LockController.TryLock(lockName, time.MicrosecondsAfterMinutes(FilesCollectedMuteDurationInMinutes))
	if !lockStatus {
		log.Error("Could not acquire lock to send file collected mails")
		return
	}
	defer c.LockController.ReleaseLock(lockName)
	logger.Info("Notifying about files collected")
	err = email.SendTemplatedEmail([]string{user.Email}, "team@ente.com", "team@ente.com", FilesCollectedSubject, FilesCollectedTemplate, nil, nil)
	if err != nil {
		log.Error("Error sending files collected email ", err)
	}
	c.NotificationHistoryRepo.SetLastNotificationTimeToNow(userID, FilesCollectedTemplateID)
}

func (c *EmailNotificationController) OnSubscriptionCancelled(userID int64) {
	user, err := c.UserRepo.Get(userID)
	if err != nil {
		log.Error("Could not find user to email", err)
		return
	}
	log.Info(fmt.Sprintf("Emailing on subscription cancellation %d", user.ID))
	err = email.SendTemplatedEmail([]string{user.Email}, "vishnu@ente.com", "vishnu@ente.com", SubscriptionCancelledSubject, SubscriptionCancelledTemplate, nil, nil)
	if err != nil {
		log.Error("Error sending email", err)
	}
}

func (c *EmailNotificationController) SayHelloToCustomers() {
	if !c.onboardingMailsEnabled() || viper.GetString("smtp.host") == "" {
		return
	}
	log.Info("Running SayHelloToCustomers")
	lockStatus := c.LockController.TryLock(CustomerHelloMailLock, time.MicrosecondsAfterHours(24))
	if !lockStatus {
		log.Error("Could not acquire lock to send customer hellos")
		return
	}
	defer c.LockController.ReleaseLock(CustomerHelloMailLock)

	users, err := c.UserRepo.GetUsersWhoUpgradedNDaysAgo(7)
	if err != nil {
		log.Error("Error while fetching users", err)
		return
	}
	if len(users) == 0 {
		return
	}
	userIDs := make([]int64, len(users))
	for i, u := range users {
		userIDs[i] = u.ID
	}
	subscribed, err := c.SubscriptionSender.Subscriptions.SubscribedUserIDs(context.Background(), userIDs, ente.ProductMailsEmailType)
	if err != nil {
		log.WithError(err).Error("Could not check Product Mails subscriptions for Hello")
		return
	}
	for _, u := range users {
		if !subscribed[u.ID] {
			continue
		}
		lastNotificationTime, err := c.NotificationHistoryRepo.GetLastNotificationTime(u.ID, CustomerHelloTemplateID)
		logger := log.WithFields(log.Fields{
			"user_id": u.ID,
			"email":   u.Email,
		})
		if err != nil {
			logger.Error("Could not fetch last notification time", err)
			continue
		}
		if lastNotificationTime > 0 {
			continue
		}
		logger.Info("Sending hello email to customer")
		err = email.SendTemplatedEmailV2([]string{u.Email}, "vishnu@ente.com", "vishnu@ente.com", CustomerHelloSubject, "base_v2.html", CustomerHelloTemplate, nil, nil)
		if err != nil {
			logger.Info("Error notifying", err)
			continue
		}
		c.NotificationHistoryRepo.SetLastNotificationTimeToNow(u.ID, CustomerHelloTemplateID)
	}
}

func (c *EmailNotificationController) SendStorageLimitExceededMails() {
	if c.isSendingStorageLimitExceededMails {
		log.Info("Skipping sending storage limit exceeded mails as another instance is still running")
		return
	}
	c.setStorageLimitExceededMailerJobStatus(true)
	defer c.setStorageLimitExceededMailerJobStatus(false)
	lockStatus := c.LockController.TryLock(StorageLimitExceededMailLock, time.MicrosecondsAfterHours(24))
	if !lockStatus {
		log.Error("Could not acquire lock to send storage limit exceeded mails")
		return
	}
	defer c.LockController.ReleaseLock(StorageLimitExceededMailLock)
	users, err := c.UserRepo.GetUsersWithIndividualPlanWhoHaveExceededStorageQuota()
	if err != nil {
		log.Error("Error while fetching user list", err)
		return
	}
	for _, u := range users {
		lastNotificationTime, err := c.NotificationHistoryRepo.GetLastNotificationTime(u.ID, StorageLimitExceededTemplateID)
		logger := log.WithFields(log.Fields{
			"user_id": u.ID,
		})
		if err != nil {
			logger.Error("Could not fetch last notification time", err)
			continue
		}
		if lastNotificationTime > 0 {
			continue
		}
		logger.Info("Alerting about storage limit exceeded")
		err = email.SendTemplatedEmail([]string{u.Email}, "team@ente.com", "team@ente.com", StorageLimitExceededSubject, StorageLimitExceededTemplate, nil, nil)
		if err != nil {
			logger.Info("Error notifying", err)
			continue
		}
		c.NotificationHistoryRepo.SetLastNotificationTimeToNow(u.ID, StorageLimitExceededTemplateID)
	}
}

func (c *EmailNotificationController) setStorageLimitExceededMailerJobStatus(isSending bool) {
	c.isSendingStorageLimitExceededMails = isSending
}
