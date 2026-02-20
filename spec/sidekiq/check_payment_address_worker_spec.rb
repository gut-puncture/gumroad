# frozen_string_literal: true

describe CheckPaymentAddressWorker do
  describe "payment address checks" do
    before do
      @previously_banned_user = create(:user, user_risk_state: "suspended_for_fraud", payment_address: "tuhins@gmail.com")
      @tos_suspended_user = create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "tos_suspended_user@gmail.com")
      @blocked_email_object = BlockedObject.block!(BLOCKED_OBJECT_TYPES[:email], "fraudulent_email@zombo.com", nil)
    end

    it "does not flag the user for fraud if there are no other banned users with the same payment address" do
      @user = create(:user, payment_address: "cleanuser@gmail.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(false)
    end

    it "flags the user for fraud if there are other banned users with the same payment address" do
      @user = create(:user, payment_address: "tuhins@gmail.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(true)
    end

    it "flags the user for fraud if a blocked email object exists for their payment address" do
      @user = create(:user, payment_address: "fraudulent_email@zombo.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(true)
    end

    it "puts the user on probation if they match users suspended for tos violation by payment address" do
      @user = create(:user, payment_address: "tos_suspended_user@gmail.com", user_risk_state: "compliant")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.on_probation?).to be(true)
      expect(@user.comments.last.content).to eq(
        "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of usage of payment address #{@user.payment_address} (from suspended for TOS violation User##{@tos_suspended_user.id})"
      )
    end

    it "puts verified compliant users on probation if they match users suspended for tos violation by payment address" do
      verified_user = create(:user, payment_address: "tos_suspended_user@gmail.com", user_risk_state: "compliant", verified: true)

      CheckPaymentAddressWorker.new.perform(verified_user.id)

      expect(verified_user.reload.on_probation?).to be(true)
    end

    it "puts verified compliant users on probation when both fraud and tos violation matches are present" do
      create(:user, user_risk_state: "suspended_for_fraud", payment_address: "shared_verified@gmail.com")
      create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "shared_verified@gmail.com")
      verified_user = create(:user, payment_address: "shared_verified@gmail.com", user_risk_state: "compliant", verified: true)

      CheckPaymentAddressWorker.new.perform(verified_user.id)

      expect(verified_user.reload.on_probation?).to be(true)
      expect(verified_user.flagged_for_fraud?).to be(false)
    end

    it "uses deterministic user id ordering in probation comment" do
      older_user = create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "ordered_users@gmail.com")
      newer_user = create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "ordered_users@gmail.com")
      user = create(:user, payment_address: "ordered_users@gmail.com", user_risk_state: "compliant")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.comments.last.content).to eq(
        "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of usage of payment address #{user.payment_address} (from suspended for TOS violation User##{older_user.id} and User##{newer_user.id})"
      )
    end

    it "mentions both payment address and fingerprint when both tos matches are present" do
      tos_fingerprint_user = create(:user, user_risk_state: "suspended_for_tos_violation")
      create(:ach_account, user: tos_fingerprint_user, stripe_fingerprint: "tos_fingerprint_123")
      user = create(:user, payment_address: "tos_suspended_user@gmail.com", user_risk_state: "compliant")
      create(:ach_account, user:, stripe_fingerprint: "tos_fingerprint_123")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.on_probation?).to be(true)
      expect(user.comments.last.content).to include("usage of payment address tos_suspended_user@gmail.com and matching bank account fingerprint")
      expect(user.comments.last.content).to include("User##{@tos_suspended_user.id}")
      expect(user.comments.last.content).to include("User##{tos_fingerprint_user.id}")
    end

    it "does not duplicate a tos user id in comment when both payment address and fingerprint match the same user" do
      tos_user = create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "duplicate_match@gmail.com")
      create(:ach_account, user: tos_user, stripe_fingerprint: "duplicate_fingerprint_123")
      user = create(:user, payment_address: "duplicate_match@gmail.com", user_risk_state: "compliant")
      create(:ach_account, user:, stripe_fingerprint: "duplicate_fingerprint_123")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.on_probation?).to be(true)
      comment_content = user.comments.last.content
      expect(comment_content.scan("User##{tos_user.id}").size).to eq(1)
    end

    it "prioritizes fraud over probation when both fraud and tos violation matches are present" do
      create(:user, user_risk_state: "suspended_for_fraud", payment_address: "shared_address@gmail.com")
      create(:user, user_risk_state: "suspended_for_tos_violation", payment_address: "shared_address@gmail.com")
      user = create(:user, payment_address: "shared_address@gmail.com", user_risk_state: "compliant")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged_for_fraud?).to be(true)
      expect(user.on_probation?).to be(false)
    end
  end

  describe "stripe fingerprint checks" do
    it "does not flag the user for fraud if there are no suspended users with the same stripe fingerprint" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")

      other_user = create(:user)
      create(:ach_account, user: other_user, stripe_fingerprint: "different_fingerprint")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "flags the user for fraud if a suspended user has the same stripe fingerprint" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_123")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_123")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "puts the user on probation if a suspended_for_tos_violation user has the same stripe fingerprint" do
      suspended_user = create(:user, user_risk_state: "suspended_for_tos_violation")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_456")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_456")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.on_probation?).to be(true)
      expect(user.flagged?).to be(false)
      expect(user.comments.last.content).to include("usage of matching bank account fingerprint")
      expect(user.comments.last.content).to include("User##{suspended_user.id}")
    end

    it "flags the user for fraud if a blocked fingerprint object exists" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "blocked_fingerprint")
      BlockedObject.block!(BLOCKED_OBJECT_TYPES[:charge_processor_fingerprint], "blocked_fingerprint", nil)

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags the user even if the suspended user's bank account is deleted (fraud history is preserved)" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      bank_account = create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_789")
      bank_account.mark_deleted!

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_789")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "does not flag if the new user's bank account is deleted" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_abc")

      user = create(:user)
      bank_account = create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_abc")
      bank_account.mark_deleted!

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "does not flag if stripe fingerprint is blank" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: nil)

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "checks all fingerprints when new user has multiple bank accounts" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "fraud_fingerprint")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")
      create(:ach_account, user:, stripe_fingerprint: "fraud_fingerprint")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags if any of the user's fingerprints is blocked" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")
      create(:ach_account, user:, stripe_fingerprint: "blocked_fingerprint_xyz")
      BlockedObject.block!(BLOCKED_OBJECT_TYPES[:charge_processor_fingerprint], "blocked_fingerprint_xyz", nil)

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end
  end

  describe "edge cases" do
    it "does not flag the user if they cannot be flagged for fraud" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint")

      already_flagged_user = create(:user, user_risk_state: "flagged_for_fraud")
      create(:ach_account, user: already_flagged_user, stripe_fingerprint: "same_fingerprint")

      CheckPaymentAddressWorker.new.perform(already_flagged_user.id)

      expect(already_flagged_user.reload.user_risk_state).to eq("flagged_for_fraud")
    end

    it "does not raise error if user is not found" do
      expect { CheckPaymentAddressWorker.new.perform(999999999) }.not_to raise_error
    end
  end
end
