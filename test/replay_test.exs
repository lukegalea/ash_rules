# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.ReplayTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshRules.Ir.Bundle
  alias AshRules.Replay
  alias AshRules.TestSupport.ReplayRuleSets.Narrow
  alias AshRules.TestSupport.ReplayRuleSets.Retyped
  alias AshRules.TestSupport.ReplayRuleSets.Screening
  alias AshRules.TestSupport.ReplayRuleSets.TierProbe
  alias AshRules.TestSupport.ReplayRuleSets.Tightened
  alias AshRules.TestSupport.RuleSets.KYC
  alias AshRules.TestSupport.RuleSets.Property

  @kyc KYC.__bundle__()
  @tightened Tightened.__bundle__()

  # Active and regulated, with valid KYC and a review: compliant everywhere.
  @clean [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :regulated},
    {:customer, :has_valid_kyc, true},
    {:customer, :reviewed_at, true}
  ]

  # Active, not regulated, KYC failed: KYC does not ask, Tightened does.
  @unregulated_failed_kyc [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :domestic},
    {:customer, :has_valid_kyc, false},
    {:customer, :reviewed_at, true}
  ]

  # Active, not regulated, KYC never checked.
  @unregulated_no_kyc [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :domestic},
    {:customer, :reviewed_at, true}
  ]

  # Active, not regulated, KYC valid.
  @unregulated_valid_kyc [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :domestic},
    {:customer, :has_valid_kyc, true},
    {:customer, :reviewed_at, true}
  ]

  # Suspended, holding money.
  @frozen [
    {:customer, :status, :suspended},
    {:checking, :owner, :customer},
    {:checking, :balance, 100}
  ]

  # Active and regulated, KYC never checked: unknown.
  @regulated_no_kyc [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :regulated},
    {:customer, :reviewed_at, true}
  ]

  defp recording(bundle, facts, id \\ nil) do
    {:ok, result} = AshRules.evaluate(bundle, facts)
    %{id: id, facts: facts, outcome: result.overall, bundle_hash: bundle.content_hash}
  end

  defp one(candidate, recording, opts \\ []) do
    %{cases: [replayed]} = Replay.run(candidate, [recording], opts)
    replayed
  end

  describe "replaying under the same bundle" do
    test "reports every evaluation unchanged, whatever it decided" do
      recordings =
        for {facts, id} <-
              Enum.with_index([
                @clean,
                @unregulated_failed_kyc,
                @unregulated_no_kyc,
                @frozen,
                @regulated_no_kyc
              ]),
            do: recording(@kyc, facts, id)

      assert Enum.map(recordings, & &1.outcome) ==
               [:compliant, :compliant, :compliant, :noncompliant, :unknown]

      report = Replay.run(@kyc, recordings)

      assert report.bundle_hash == @kyc.content_hash
      assert report.counts.unchanged == 5
      assert Enum.sum(Map.values(report.counts)) == 5

      for replayed <- report.cases do
        assert replayed.outcome == :unchanged
        assert replayed.reason == nil
        assert replayed.changed_rules == []
        assert replayed.before == replayed.after
      end
    end

    property "any recorded fact set replays unchanged under its own bundle" do
      bundle = Property.__bundle__()

      candidates =
        for subject <- [:customer, :acct1],
            {predicate, values} <- [
              p_a: [:x, :y],
              p_b: [true, false],
              p_c: [0, 1],
              p_d: [true, false],
              owner: [:customer]
            ],
            value <- values,
            do: {subject, predicate, value}

      check all(facts <- uniq_list_of(member_of(candidates), max_length: 8)) do
        assert %{cases: [%{outcome: :unchanged}]} =
                 Replay.run(bundle, [recording(bundle, facts)])
      end
    end
  end

  describe "comparing with a candidate" do
    test "a pass that the candidate blocks is now_fails, naming the rule" do
      replayed =
        one(@tightened, recording(@kyc, @unregulated_failed_kyc, "ev-1"), bundles: [@kyc])

      assert replayed.id == "ev-1"
      assert replayed.outcome == :now_fails
      assert replayed.before == :compliant
      assert replayed.after == :noncompliant

      assert replayed.changed_rules == [
               %{rule_id: "kyc.valid_required", before: :not_applicable, after: :noncompliant}
             ]
    end

    test "a pass that becomes unknown is now_fails: missing data is never a pass" do
      replayed = one(@tightened, recording(@kyc, @unregulated_no_kyc), bundles: [@kyc])

      assert replayed.outcome == :now_fails
      assert replayed.after == :unknown

      assert replayed.changed_rules == [
               %{rule_id: "kyc.valid_required", before: :not_applicable, after: :unknown}
             ]
    end

    test "a pass that passes for another reason is still_passes" do
      replayed = one(@tightened, recording(@kyc, @unregulated_valid_kyc), bundles: [@kyc])

      assert replayed.outcome == :still_passes
      assert {replayed.before, replayed.after} == {:compliant, :compliant}

      assert replayed.changed_rules == [
               %{rule_id: "kyc.valid_required", before: :not_applicable, after: :compliant}
             ]
    end

    test "a failure that now passes is changed" do
      replayed = one(@kyc, recording(@tightened, @unregulated_failed_kyc), bundles: [@tightened])

      assert replayed.outcome == :changed
      assert {replayed.before, replayed.after} == {:noncompliant, :compliant}
    end

    test "a failure with the same rule outcomes under a candidate is unchanged" do
      for facts <- [@frozen, @regulated_no_kyc, @clean] do
        replayed = one(@tightened, recording(@kyc, facts), bundles: [@kyc])
        assert replayed.outcome == :unchanged
        assert replayed.changed_rules == []
      end
    end

    test "a rule the candidate drops is named with after: nil, and its facts are left out" do
      replayed =
        one(Narrow.__bundle__(), recording(@kyc, @clean ++ [{:checking, :owner, :customer}]),
          bundles: [@kyc]
        )

      assert replayed.outcome == :still_passes

      assert replayed.changed_rules == [
               %{rule_id: "acct.balance_frozen", before: :not_applicable, after: nil}
             ]
    end

    test "counts are zero-filled and cover every case" do
      report =
        Replay.run(
          @tightened,
          [
            recording(@kyc, @unregulated_failed_kyc),
            recording(@kyc, @clean),
            %{facts: nil, outcome: :compliant, bundle_hash: @kyc.content_hash}
          ],
          bundles: [@kyc]
        )

      assert report.counts == %{
               now_fails: 1,
               changed: 0,
               still_passes: 0,
               unchanged: 1,
               unreproducible: 1
             }

      assert Enum.map(report.cases, & &1.id) == [0, 1, 2]
    end

    test "the outcomes are listed with labels, in reading order" do
      assert Keyword.keys(Replay.outcomes()) ==
               [:now_fails, :changed, :still_passes, :unchanged, :unreproducible]
    end
  end

  describe "a rule that reads a fact the recording never held" do
    test "is unreproducible, never a pass, and names the rule and predicate" do
      replayed = one(Screening.__bundle__(), recording(@kyc, @clean), bundles: [@kyc])

      assert replayed.outcome == :unreproducible

      assert replayed.reason ==
               {:unrecorded_facts,
                [%{rule_id: "kyc.screening_required", predicates: ["screened"]}]}

      assert {replayed.before, replayed.after, replayed.changed_rules} == {nil, nil, []}
    end

    test "is ignored when applicability reads only recorded facts and does not apply" do
      replayed = one(Screening.__bundle__(), recording(@kyc, @frozen), bundles: [@kyc])

      assert replayed.reason == nil
      assert replayed.outcome == :changed
      assert replayed.after == :not_applicable
    end

    test "in applicability is unreproducible even when the rule does not apply" do
      replayed = one(TierProbe.__bundle__(), recording(@kyc, @clean), bundles: [@kyc])

      assert replayed.outcome == :unreproducible

      assert replayed.reason ==
               {:unrecorded_facts, [%{rule_id: "tier.gold_kyc", predicates: ["tier"]}]}
    end
  end

  describe "by gap" do
    defp gap(replayed, name), do: Enum.find(replayed.gaps, &(&1.gap == name))

    test "each gap either bundle files a rule under answers for itself, in order" do
      replayed = one(@tightened, recording(@kyc, @unregulated_failed_kyc), bundles: [@kyc])

      assert Enum.map(replayed.gaps, & &1.gap) == [
               "acct.balance",
               "kyc.review",
               "kyc.valid_required"
             ]

      assert gap(replayed, "kyc.valid_required") == %{
               gap: "kyc.valid_required",
               before: :not_applicable,
               after: :noncompliant,
               changed_rules: replayed.changed_rules,
               unrecorded: []
             }

      assert %{before: :compliant, after: :compliant, changed_rules: []} =
               gap(replayed, "kyc.review")
    end

    test "a second failure is seen although the overall outcome stays the same" do
      facts = [
        {:customer, :reviewed_at, false}
        | List.delete(@unregulated_failed_kyc, {:customer, :reviewed_at, true})
      ]

      replayed = one(@tightened, recording(@kyc, facts), bundles: [@kyc])

      assert {replayed.before, replayed.after} == {:noncompliant, :noncompliant}

      assert %{before: :not_applicable, after: :noncompliant} =
               gap(replayed, "kyc.valid_required")
    end

    test "a gap one bundle files no rule under is nil there, not an outcome" do
      dropped = one(Narrow.__bundle__(), recording(@kyc, @clean), bundles: [@kyc])
      assert %{before: :not_applicable, after: nil, unrecorded: []} = gap(dropped, "acct.balance")

      added = one(@kyc, recording(Narrow.__bundle__(), @clean), bundles: [Narrow.__bundle__()])

      assert %{before: nil, after: nil, unrecorded: [%{rule_id: "acct.balance_frozen"}]} =
               gap(added, "acct.balance")
    end

    test "a rule over a fact never recorded leaves the other gaps readable" do
      replayed = one(Screening.__bundle__(), recording(@kyc, @clean), bundles: [@kyc])

      assert {:unrecorded_facts, unrecorded} = replayed.reason

      assert gap(replayed, "kyc.screening") == %{
               gap: "kyc.screening",
               before: nil,
               after: nil,
               changed_rules: [],
               unrecorded: unrecorded
             }

      assert %{before: :compliant, after: nil, unrecorded: []} = gap(replayed, "kyc.review")
    end

    test "each bundle combines a gap's rules by its own algorithm" do
      [_frozen, first, second] = @kyc.rules
      under = fn rule, gap -> %{rule | outcome: %{rule.outcome | gap: gap}} end
      rules = [under.(first, nil), under.(second, nil)]
      deny = Bundle.new(rules, @kyc.fact_schema, combining: :deny_overrides)
      sole = Bundle.new(rules, @kyc.fact_schema, combining: :only_one_applicable)

      # Two rules of the baseline that both apply to an active, regulated customer.
      facts = @clean
      {:ok, %{requirements: requirements}} = AshRules.evaluate(deny, facts)
      outcomes = Enum.map(requirements, & &1.outcome)
      assert Enum.count(outcomes, &(&1 != :not_applicable)) == 2

      assert [%{gap: nil, before: before, after: after_}] =
               one(sole, recording(deny, facts), bundles: [deny]).gaps

      assert before == AshRules.Combining.combine(:deny_overrides, outcomes)
      assert after_ == :error
    end

    test "is empty when the recording itself did not reproduce, or the candidate refused it" do
      recording = recording(@kyc, @clean)

      assert one(@tightened, %{recording | outcome: :noncompliant}, bundles: [@kyc]).gaps == []
      assert one(@tightened, %{recording | facts: nil}, bundles: [@kyc]).gaps == []
      assert one(@kyc, nil).gaps == []
      assert one(Retyped.__bundle__(), recording(@kyc, @frozen), bundles: [@kyc]).gaps == []
    end
  end

  describe "a recording that cannot be replayed is unreproducible, never a pass" do
    setup do
      %{good: recording(@kyc, @clean)}
    end

    test "without facts", %{good: good} do
      for recording <- [%{good | facts: nil}, Map.delete(good, :facts), %{good | facts: "x"}] do
        assert %{outcome: :unreproducible, reason: :facts_missing} = one(@kyc, recording)
      end
    end

    test "when the recording is not a map" do
      assert %{outcome: :unreproducible, reason: :facts_missing, id: 0} = one(@kyc, nil)
    end

    test "without a valid recorded outcome", %{good: good} do
      for outcome <- [nil, :maybe, "maybe", 1] do
        assert %{outcome: :unreproducible, reason: :outcome_missing} =
                 one(@kyc, %{good | outcome: outcome})
      end
    end

    test "a recorded outcome in its string form is read", %{good: good} do
      assert %{outcome: :unchanged} = one(@kyc, %{good | outcome: "compliant"})
    end

    test "without a bundle hash", %{good: good} do
      for recording <- [%{good | bundle_hash: nil}, Map.delete(good, :bundle_hash)] do
        assert %{outcome: :unreproducible, reason: :bundle_hash_missing} = one(@kyc, recording)
      end
    end

    test "when the recorded bundle is not given" do
      assert %{outcome: :unreproducible, reason: :recorded_bundle_missing} =
               one(@tightened, recording(@kyc, @unregulated_failed_kyc))
    end

    test "when the facts do not reproduce the recorded outcome", %{good: good} do
      replayed = one(@tightened, %{good | outcome: :noncompliant}, bundles: [@kyc])

      assert replayed.outcome == :unreproducible
      assert replayed.reason == {:does_not_reproduce, :compliant}
      assert {replayed.before, replayed.after} == {nil, nil}
    end

    test "when the recorded bundle refuses the facts", %{good: good} do
      recording = %{good | facts: [{:customer, :undeclared, true} | good.facts]}

      assert %{outcome: :unreproducible, reason: {:recorded_bundle_refused, message}} =
               one(@kyc, recording)

      assert message =~ "undeclared"
    end

    test "when the candidate refuses the facts" do
      replayed = one(Retyped.__bundle__(), recording(@kyc, @frozen), bundles: [@kyc])

      assert %{outcome: :unreproducible, reason: {:candidate_refused, message}} = replayed
      assert message =~ "balance"
    end
  end
end
