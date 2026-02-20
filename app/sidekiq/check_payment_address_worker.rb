# frozen_string_literal: true

class CheckPaymentAddressWorker
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :default

  def perform(user_id)
    user = User.find_by(id: user_id)
    return unless user

    should_flag_for_fraud = payment_address_matches_suspended_for_fraud_account?(user) ||
                            stripe_fingerprint_matches_suspended_for_fraud_account_or_blocked_fingerprint?(user)

    if should_flag_for_fraud && user.can_flag_for_fraud?
      begin
        user.flag_for_fraud!(author_name: "CheckPaymentAddress")
        return
      rescue StateMachines::InvalidTransition
      end
    end

    probate_if_related_to_suspended_for_tos_violation_account(user)
  end

  private
    def payment_address_matches_suspended_for_fraud_account?(user)
      return false if user.payment_address.blank?

      suspended_accounts_with_same_payment_address = User.where(
        payment_address: user.payment_address,
        user_risk_state: "suspended_for_fraud"
      ).where.not(id: user.id)

      blocked_email = BlockedObject.find_active_object(user.payment_address)

      suspended_accounts_with_same_payment_address.exists? || blocked_email.present?
    end

    def probate_if_related_to_suspended_for_tos_violation_account(user)
      return unless user.compliant? || user.not_reviewed?

      suspended_tos_violation_user_ids_by_payment_address = suspended_for_tos_violation_user_ids_with_same_payment_address(user)
      suspended_tos_violation_user_ids_by_fingerprint = suspended_for_tos_violation_user_ids_with_same_stripe_fingerprint(user)
      suspended_tos_violation_user_ids = (suspended_tos_violation_user_ids_by_payment_address + suspended_tos_violation_user_ids_by_fingerprint).uniq.sort
      return if suspended_tos_violation_user_ids.empty?

      user.put_on_probation!(
        author_name: "CheckPaymentAddress",
        content: "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of #{probation_reason(user, suspended_tos_violation_user_ids_by_payment_address, suspended_tos_violation_user_ids_by_fingerprint)} (from suspended for TOS violation #{formatted_user_ids(suspended_tos_violation_user_ids)})"
      )
    end

    def suspended_for_tos_violation_user_ids_with_same_payment_address(user)
      return [] if user.payment_address.blank?

      User.where(
        payment_address: user.payment_address,
        user_risk_state: "suspended_for_tos_violation"
      ).where.not(id: user.id).order(:id).pluck(:id)
    end

    def suspended_for_tos_violation_user_ids_with_same_stripe_fingerprint(user)
      fingerprints = stripe_fingerprints_for(user)
      return [] if fingerprints.empty?

      BankAccount.joins(:user)
        .where(stripe_fingerprint: fingerprints)
        .where.not(user_id: user.id)
        .where(users: { user_risk_state: "suspended_for_tos_violation" })
        .distinct
        .pluck(:user_id)
    end

    def stripe_fingerprint_matches_suspended_for_fraud_account_or_blocked_fingerprint?(user)
      fingerprints = stripe_fingerprints_for(user)
      return false if fingerprints.empty?

      suspended_accounts_with_same_fingerprint = BankAccount
        .joins(:user)
        .where(stripe_fingerprint: fingerprints)
        .where.not(user_id: user.id)
        .where(users: { user_risk_state: "suspended_for_fraud" })

      return true if suspended_accounts_with_same_fingerprint.exists?

      BlockedObject.find_active_objects(fingerprints).present?
    end

    def probation_reason(user, suspended_tos_violation_user_ids_by_payment_address, suspended_tos_violation_user_ids_by_fingerprint)
      if suspended_tos_violation_user_ids_by_payment_address.any? && suspended_tos_violation_user_ids_by_fingerprint.any?
        "usage of payment address #{user.payment_address} and matching bank account fingerprint"
      elsif suspended_tos_violation_user_ids_by_payment_address.any?
        "usage of payment address #{user.payment_address}"
      else
        "usage of matching bank account fingerprint"
      end
    end

    def stripe_fingerprints_for(user)
      user.alive_bank_accounts.where.not(stripe_fingerprint: [nil, ""]).distinct.order(:stripe_fingerprint).pluck(:stripe_fingerprint)
    end

    def formatted_user_ids(user_ids)
      user_ids.map { |id| "User##{id}" }.to_sentence
    end
end
