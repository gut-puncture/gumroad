# frozen_string_literal: true

describe ProbateAccountsWithPaymentAddressWorker do
  describe "#perform" do
    context "with payment address" do
      before do
        @suspended_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "suspended_for_tos_violation")
      end

      it "puts compliant and not_reviewed users with the same payment address on probation" do
        compliant_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "compliant")
        not_reviewed_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "not_reviewed")

        described_class.new.perform(@suspended_user.id)

        expected_comment = "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of usage of payment address #{@suspended_user.payment_address} (from suspended for TOS violation User##{@suspended_user.id})"

        expect(compliant_user.reload.on_probation?).to be(true)
        expect(not_reviewed_user.reload.on_probation?).to be(true)
        expect(compliant_user.comments.last.content).to eq(expected_comment)
        expect(not_reviewed_user.comments.last.content).to eq(expected_comment)
        expect(compliant_user.comments.last.author_name).to eq(ProbateAccountsWithPaymentAddressWorker::PROBATE_ACCOUNTS_WITH_PAYMENT_ADDRESS_AUTHOR_NAME)
      end

      it "does not change users that are already suspended or already on probation" do
        already_suspended_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "suspended_for_fraud")
        already_probated_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "on_probation")

        initial_suspended_comment_count = already_suspended_user.comments.count
        initial_probated_comment_count = already_probated_user.comments.count

        described_class.new.perform(@suspended_user.id)

        expect(already_suspended_user.reload.suspended?).to be(true)
        expect(already_probated_user.reload.on_probation?).to be(true)
        expect(already_suspended_user.comments.count).to eq(initial_suspended_comment_count)
        expect(already_probated_user.comments.count).to eq(initial_probated_comment_count)
      end

      it "does not put users with different payment addresses on probation" do
        other_user = create(:user, payment_address: "other@paypal.com", user_risk_state: "compliant")

        described_class.new.perform(@suspended_user.id)

        expect(other_user.reload.on_probation?).to be(false)
      end

      it "does not duplicate probation comment when user matches both payment address and stripe fingerprint" do
        create(:ach_account, user: @suspended_user, stripe_fingerprint: "same_fingerprint")
        matched_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "compliant")
        create(:ach_account, user: matched_user, stripe_fingerprint: "same_fingerprint")

        described_class.new.perform(@suspended_user.id)

        expect(matched_user.reload.on_probation?).to be(true)
        expect(matched_user.comments.count).to eq(1)
      end
    end

    context "with stripe fingerprint" do
      before do
        @suspended_user = create(:user, user_risk_state: "suspended_for_tos_violation")
        create(:ach_account, user: @suspended_user, stripe_fingerprint: "tos_fingerprint")
      end

      it "puts compliant and not_reviewed users with same fingerprint on probation" do
        compliant_user = create(:user, user_risk_state: "compliant")
        create(:ach_account, user: compliant_user, stripe_fingerprint: "tos_fingerprint")

        not_reviewed_user = create(:user, user_risk_state: "not_reviewed")
        create(:ach_account, user: not_reviewed_user, stripe_fingerprint: "tos_fingerprint")

        described_class.new.perform(@suspended_user.id)

        expected_comment = "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of usage of bank account fingerprint tos_fingerprint (from suspended for TOS violation User##{@suspended_user.id})"

        expect(compliant_user.reload.on_probation?).to be(true)
        expect(not_reviewed_user.reload.on_probation?).to be(true)
        expect(compliant_user.comments.last.content).to eq(expected_comment)
        expect(not_reviewed_user.comments.last.content).to eq(expected_comment)
      end

      it "does not put users with different fingerprint on probation" do
        other_user = create(:user, user_risk_state: "compliant")
        create(:ach_account, user: other_user, stripe_fingerprint: "other_fingerprint")

        described_class.new.perform(@suspended_user.id)

        expect(other_user.reload.on_probation?).to be(false)
      end
    end

    it "does nothing when suspended user has no payment address" do
      suspended_user_without_payment_address = create(:user, payment_address: nil, user_risk_state: "suspended_for_tos_violation")
      other_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "compliant")

      described_class.new.perform(suspended_user_without_payment_address.id)

      expect(other_user.reload.on_probation?).to be(false)
    end

    it "does nothing when source user is no longer suspended for tos violation" do
      not_suspended_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "compliant")
      other_user = create(:user, payment_address: "sameuser@paypal.com", user_risk_state: "compliant")

      described_class.new.perform(not_suspended_user.id)

      expect(other_user.reload.on_probation?).to be(false)
    end
  end
end
