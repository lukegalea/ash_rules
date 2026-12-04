# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.TestSupport.ReplayRuleSets.Tightened do
  @moduledoc false

  # The KYC rule set with one change: valid KYC is required of every active
  # customer, not only regulated ones.

  use AshRules

  fact_schema do
    fact(:status, :atom, one_of: [:active, :suspended])
    fact(:jurisdiction, :atom)
    fact(:has_valid_kyc, :boolean, missing: :unknown)
    fact(:reviewed_at, :boolean, missing: :no_fact)
    fact(:balance, :integer)
    fact(:owner, :atom)
  end

  rule "suspended customer with non-zero balance is a finding",
    id: "acct.balance_frozen",
    severity: :low,
    message: "account %{account} holds a non-zero balance while suspended",
    controls: ["AC-02"] do
    when_requires(
      has(:customer, :status, :suspended),
      has(var(:account), :owner, :customer)
    )

    fails_when(neg(var(:account), :balance, 0))
    outcome(:noncompliant, gap: "acct.balance")
  end

  rule "active customer requires valid KYC",
    id: "kyc.valid_required",
    severity: :medium do
    when_requires(has(:customer, :status, :active))
    fails_when(neg(:customer, :has_valid_kyc, true))
    outcome(:noncompliant, gap: "kyc.valid_required")
  end

  rule "active regulated customer requires a recorded review",
    id: "kyc.review_required",
    severity: :high do
    when_requires(has(:customer, :status, :active))
    fails_when(neg(:customer, :reviewed_at, true))
    outcome(:noncompliant, gap: "kyc.review")
  end
end

defmodule AshRules.TestSupport.ReplayRuleSets.Screening do
  @moduledoc false

  # The KYC schema plus a predicate no KYC recording could hold, read by a
  # failure condition: active customers must have been screened.

  use AshRules

  fact_schema do
    fact(:status, :atom, one_of: [:active, :suspended])
    fact(:jurisdiction, :atom)
    fact(:has_valid_kyc, :boolean, missing: :unknown)
    fact(:reviewed_at, :boolean, missing: :no_fact)
    fact(:balance, :integer)
    fact(:owner, :atom)
    fact(:screened, :boolean, missing: :no_fact)
  end

  rule "active customer must be screened",
    id: "kyc.screening_required",
    severity: :high do
    when_requires(has(:customer, :status, :active))
    fails_when(neg(:customer, :screened, true))
    outcome(:noncompliant, gap: "kyc.screening")
  end
end

defmodule AshRules.TestSupport.ReplayRuleSets.TierProbe do
  @moduledoc false

  # A predicate no KYC recording could hold, read by applicability through a
  # variable probe: with no facts it finds nothing and the rule does not apply.

  use AshRules

  fact_schema do
    fact(:status, :atom, one_of: [:active, :suspended])
    fact(:jurisdiction, :atom)
    fact(:has_valid_kyc, :boolean, missing: :unknown)
    fact(:reviewed_at, :boolean, missing: :no_fact)
    fact(:balance, :integer)
    fact(:owner, :atom)
    fact(:tier, :atom, one_of: [:gold, :basic])
  end

  rule "gold accounts must hold valid KYC",
    id: "tier.gold_kyc",
    severity: :high do
    when_requires(has(var(:account), :tier, :gold))
    fails_when(neg(:customer, :has_valid_kyc, true))
    outcome(:noncompliant, gap: "tier.gold_kyc")
  end
end

defmodule AshRules.TestSupport.ReplayRuleSets.Narrow do
  @moduledoc false

  # The KYC rule set without accounts: `balance` and `owner` and the rule
  # reading them are gone.

  use AshRules

  fact_schema do
    fact(:status, :atom, one_of: [:active, :suspended])
    fact(:jurisdiction, :atom)
    fact(:has_valid_kyc, :boolean, missing: :unknown)
    fact(:reviewed_at, :boolean, missing: :no_fact)
  end

  rule "active regulated customer requires valid KYC",
    id: "kyc.valid_required",
    severity: :medium do
    when_requires(
      has(:customer, :status, :active),
      has(:customer, :jurisdiction, :regulated)
    )

    fails_when(neg(:customer, :has_valid_kyc, true))
    outcome(:noncompliant, gap: "kyc.valid_required")
  end

  rule "active regulated customer requires a recorded review",
    id: "kyc.review_required",
    severity: :high do
    when_requires(has(:customer, :status, :active))
    fails_when(neg(:customer, :reviewed_at, true))
    outcome(:noncompliant, gap: "kyc.review")
  end
end

defmodule AshRules.TestSupport.ReplayRuleSets.Retyped do
  @moduledoc false

  # `balance` is now a string: recorded integer balances no longer type-check.

  use AshRules

  fact_schema do
    fact(:status, :atom, one_of: [:active, :suspended])
    fact(:balance, :string)
  end

  rule "suspended customer is a finding", id: "status.suspended", severity: :low do
    when_requires(has(:customer, :status, :suspended))
    fails_when(has(:customer, :status, :suspended))
    outcome(:noncompliant, gap: "status.suspended")
  end
end
