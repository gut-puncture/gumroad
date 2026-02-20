# frozen_string_literal: true

class ProbateAccountsWithPaymentAddressWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  PROBATE_ACCOUNTS_WITH_PAYMENT_ADDRESS_AUTHOR_NAME = "probate_sellers_other_accounts"

  def perform(user_id)
    suspended_user = User.with_user_risk_state(:suspended_for_tos_violation).find_by(id: user_id)
    return unless suspended_user

    probate_users_with_same_payment_address(suspended_user)
    probate_users_with_same_stripe_fingerprint(suspended_user)
  end

  private
    def probate_users_with_same_payment_address(suspended_user)
      return if suspended_user.payment_address.blank?

      eligible_users
        .where(payment_address: suspended_user.payment_address)
        .where.not(id: suspended_user.id)
        .find_each(batch_size: 100) do |user|
          probate_user(user, suspended_user, "payment address", suspended_user.payment_address)
        end
    end

    def probate_users_with_same_stripe_fingerprint(suspended_user)
      fingerprints = suspended_user.bank_accounts.where.not(stripe_fingerprint: [nil, ""]).distinct.pluck(:stripe_fingerprint)
      return if fingerprints.empty?

      user_ids_with_same_fingerprint = BankAccount.alive
        .where(stripe_fingerprint: fingerprints)
        .where.not(user_id: suspended_user.id)
        .distinct
        .pluck(:user_id)

      eligible_users.where(id: user_ids_with_same_fingerprint).find_each do |user|
        matching_fingerprint = (fingerprints & user.alive_bank_accounts.where.not(stripe_fingerprint: [nil, ""]).distinct.pluck(:stripe_fingerprint)).first
        next if matching_fingerprint.blank?

        probate_user(user, suspended_user, "bank account fingerprint", matching_fingerprint)
      end
    end

    def eligible_users
      User.with_user_risk_state(:not_reviewed, :compliant)
    end

    def probate_user(user, suspended_user, identifier_type, identifier_value)
      user.put_on_probation(
        author_name: PROBATE_ACCOUNTS_WITH_PAYMENT_ADDRESS_AUTHOR_NAME,
        content: "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of usage of #{identifier_type} #{identifier_value} (from suspended for TOS violation User##{suspended_user.id})"
      )
    end
end
