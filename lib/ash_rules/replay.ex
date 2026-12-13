# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.Replay do
  @moduledoc """
  What a candidate bundle would have decided about evaluations already recorded.

  When a rule set changes, the question before activating it is what the change does to the
  subjects that were already evaluated: which still pass, which now fail, and which can no
  longer be put to the rules at all. A host keeps, for each evaluation, the facts it was given,
  the overall outcome and the content hash of the bundle in force. This module re-evaluates
  those facts under a candidate bundle and classifies each one.

      recordings = [
        %{id: "ev-1", facts: facts, outcome: :compliant, bundle_hash: old.content_hash},
        ...
      ]

      %{counts: counts, cases: cases} = AshRules.Replay.run(candidate, recordings, bundles: [old])

  ## Pure

  Replay reads nothing but its arguments: the facts are the ones the caller recorded, and the
  bundles they were recorded under are passed in `:bundles`. It writes nothing, starts nothing
  and calls nothing outside this package, so it is safe to run offline in a release gate.

  ## The baseline control

  Before a recording is compared with the candidate, its facts are re-evaluated under the
  bundle it was recorded under. Only when that reproduces the recorded outcome does the
  recording count. If it does not, the facts did not survive the record (or the recording was
  made with something other than these facts), and the case is `:unreproducible`, never
  compared. That makes every difference the candidate's doing, and it gives the per-rule
  outcomes the candidate is compared with, so each case names the rules whose outcome changed.

  ## Facts the candidate asks for that were never recorded

  A recording can only hold facts its own bundle declared. A candidate rule that reads a
  predicate the recorded bundle did not declare would be deciding over data nobody collected:
  its absence semantics would turn "never recorded" into `false`, `:unknown`, or a variable
  probe that silently finds nothing. Such a rule makes the case `:unreproducible`, naming the
  rule and the predicates. The one exception is a rule whose applicability reads only recorded
  predicates and is `:not_applicable` under the candidate: its failure conditions were never
  reached, so what they would have read does not matter.

  Recorded facts whose predicate the candidate no longer declares are left out of the
  candidate's evaluation. No candidate rule can read them.

  ## Outcomes

  Each case gets one of `outcomes/0`. A *pass* is an overall `:compliant` or `:not_applicable`;
  `:noncompliant`, `:unknown` and `:error` are the three outcomes a host blocks on.

    * `:now_fails`: passed when recorded, blocks under the candidate. A pass that becomes
      `:unknown` or `:error` is `:now_fails`: missing data is never a pass;
    * `:changed`: did not pass when recorded, and the candidate decides differently (a
      different overall outcome, or the same one from different rules);
    * `:still_passes`: passed when recorded and passes under the candidate, with a different
      overall outcome or different rule outcomes;
    * `:unchanged`: the same overall outcome and the same outcome for every rule;
    * `:unreproducible`: the case could not be replayed; `reason` says why (see below).

  The reasons for `:unreproducible`:

    * `:facts_missing`: the recording has no list of facts;
    * `:outcome_missing`: the recording has no valid recorded outcome;
    * `:bundle_hash_missing`: the recording does not say which bundle it was recorded under;
    * `:recorded_bundle_missing`: neither `:bundles` nor the candidate has that hash;
    * `{:recorded_bundle_refused, message}`: the recorded bundle refused the facts;
    * `{:does_not_reproduce, outcome}`: the recorded bundle gives `outcome`, not the
      recorded one;
    * `{:candidate_refused, message}`: the candidate refused the facts (a fact's type
      changed, say);
    * `{:unrecorded_facts, [%{rule_id: id, predicates: names}]}`: candidate rules read
      predicates the recording could not hold (see above).

  ## Result

  Plain maps, with no struct, so a host can render or store them without depending on a type
  from this package:

      %{
        bundle_hash: "…",                 # the candidate's content hash
        counts: %{now_fails: 1, unchanged: 41, ...},  # every outcome, zero-filled
        cases: [
          %{
            id: "ev-1",                   # the recording's id, or its index
            outcome: :now_fails,
            reason: nil,                  # set for :unreproducible only
            recorded: %{outcome: :compliant, bundle_hash: "…"},
            before: :compliant,           # the recorded bundle's overall outcome, replayed
            after: :noncompliant,         # the candidate's
            changed_rules: [
              %{rule_id: "kyc.review_required", before: :compliant, after: :noncompliant}
            ],
            gaps: [
              %{
                gap: "kyc.review",
                before: :compliant,       # this gap's outcome, replayed
                after: :noncompliant,     # the candidate's
                changed_rules: [...],     # of the rules filed under it
                unrecorded: []            # of the rules filed under it, see below
              }
            ]
          }
        ]
      }

  `changed_rules` lists every rule whose outcome differs, in rule id order. A rule only one of
  the two bundles has appears with `nil` on the other side. An `:unreproducible` case has
  `before: nil`, `after: nil` and `changed_rules: []`: there is no answer to show that the
  recording can vouch for.

  ## By gap

  A bundle's overall outcome hides a change when something else already fails: a subject that
  fails one control and now fails a second is `:noncompliant` before and after. `gaps` answers
  for each gap either bundle files a rule under (`outcome gap: ...`), in gap order: the
  combined outcome of that gap's rules alone, by each bundle's own combining algorithm. A gap
  that one of the two bundles files no rule under has `nil` on that side: not an outcome, so
  never a pass. The rules with no gap answer together, under `gap: nil`.

  `gaps` is filled whenever the recording itself was reproduced, so also for a case whose only
  reason is `:unrecorded_facts`. There the gap of each such rule names it in `unrecorded` and
  has `after: nil`, and every other gap compares as usual: a new rule that asks for a new fact
  leaves the other gaps' answers readable. Every other `:unreproducible` case has `gaps: []`.
  """

  alias AshRules.Combining
  alias AshRules.Ir.Bundle
  alias AshRules.Ir.FactSchema
  alias AshRules.Ir.Predicate
  alias AshRules.Ir.Rule
  alias AshRules.Outcome
  alias AshRules.Result

  @typedoc "One replayed case's classification."
  @type outcome :: :now_fails | :changed | :still_passes | :unchanged | :unreproducible

  @typedoc "Why a case could not be replayed."
  @type reason ::
          :facts_missing
          | :outcome_missing
          | :bundle_hash_missing
          | :recorded_bundle_missing
          | {:recorded_bundle_refused, term()}
          | {:does_not_reproduce, Outcome.t()}
          | {:candidate_refused, term()}
          | {:unrecorded_facts, [%{rule_id: String.t(), predicates: [String.t()]}]}

  @typedoc """
  A recorded evaluation to replay. `facts` are the triples the evaluation was given,
  `outcome` its overall outcome (an outcome atom, or its string form) and `bundle_hash` the
  content hash of the bundle it ran under. `id` is optional; without one, a case is
  identified by the recording's index in the list.
  """
  @type recording :: %{
          optional(:id) => term(),
          optional(:facts) => [AshRules.Facts.triple()] | nil,
          optional(:outcome) => Outcome.t() | String.t() | nil,
          optional(:bundle_hash) => String.t() | nil
        }

  @type rule_change :: %{
          rule_id: String.t(),
          before: Outcome.t() | nil,
          after: Outcome.t() | nil
        }

  @type replayed_case :: %{
          id: term(),
          outcome: outcome(),
          reason: reason() | nil,
          recorded: %{outcome: term(), bundle_hash: term()},
          before: Outcome.t() | nil,
          after: Outcome.t() | nil,
          changed_rules: [rule_change()],
          gaps: [gap_change()]
        }

  @typedoc "One gap's outcome before and after; `nil` where a bundle files no rule under it."
  @type gap_change :: %{
          gap: String.t() | nil,
          before: Outcome.t() | nil,
          after: Outcome.t() | nil,
          changed_rules: [rule_change()],
          unrecorded: [%{rule_id: String.t(), predicates: [String.t()]}]
        }

  @type report :: %{
          bundle_hash: String.t(),
          counts: %{outcome() => non_neg_integer()},
          cases: [replayed_case()]
        }

  @passing [:compliant, :not_applicable]

  @doc """
  The outcomes in the order a reader should see them, each with an English label. A host
  translates the labels in its own catalogue.
  """
  @spec outcomes() :: [{outcome(), String.t()}]
  def outcomes do
    [
      now_fails: "Now fails",
      changed: "Changed",
      still_passes: "Still passes",
      unchanged: "Unchanged",
      unreproducible: "Could not be reproduced"
    ]
  end

  @doc """
  Replays `recordings` under `candidate` and classifies each one. See the moduledoc.

  Options:

    * `:bundles`: the bundles the recordings were made under. Each recording's
      `bundle_hash` is looked up among these and the candidate. A recording made under a
      bundle that is not given is `:unreproducible`.
  """
  @spec run(Bundle.t(), [recording()], keyword()) :: report()
  def run(%Bundle{} = candidate, recordings, opts \\ []) when is_list(recordings) do
    bundles =
      opts
      |> Keyword.get(:bundles, [])
      |> Enum.concat([candidate])
      |> Map.new(&{&1.content_hash, &1})

    cases =
      recordings
      |> Enum.with_index()
      |> Enum.map(fn {recording, index} -> replay(recording, index, candidate, bundles) end)

    zero = Map.new(outcomes(), fn {outcome, _label} -> {outcome, 0} end)

    %{
      bundle_hash: candidate.content_hash,
      counts: Enum.reduce(cases, zero, &Map.update!(&2, &1.outcome, fn n -> n + 1 end)),
      cases: cases
    }
  end

  defp replay(recording, index, candidate, bundles) when is_map(recording) do
    recorded_outcome = recorded_outcome(Map.get(recording, :outcome))
    hash = Map.get(recording, :bundle_hash)
    facts = Map.get(recording, :facts)

    base = %{
      id: id(Map.get(recording, :id), index),
      outcome: nil,
      reason: nil,
      recorded: %{outcome: Map.get(recording, :outcome), bundle_hash: hash},
      before: nil,
      after: nil,
      changed_rules: [],
      gaps: []
    }

    with {:ok, facts} <- require_facts(facts),
         {:ok, recorded_outcome} <- recorded_outcome,
         {:ok, recorded_bundle} <- recorded_bundle(hash, bundles),
         {:ok, baseline} <- baseline(recorded_bundle, facts, recorded_outcome),
         {:ok, result} <- candidate(candidate, facts) do
      changed = changed_rules(baseline.requirements, result.requirements)
      unrecorded = unrecorded_rules(candidate, recorded_bundle, result)
      base = %{base | gaps: gaps(baseline, result, unrecorded)}

      if unrecorded == [] do
        %{
          base
          | outcome: classify(baseline.overall, result.overall, changed),
            before: baseline.overall,
            after: result.overall,
            changed_rules: changed
        }
      else
        %{base | outcome: :unreproducible, reason: {:unrecorded_facts, unrecorded}}
      end
    else
      {:unreproducible, reason} -> %{base | outcome: :unreproducible, reason: reason}
    end
  end

  defp replay(_recording, index, _candidate, _bundles) do
    %{
      id: index,
      outcome: :unreproducible,
      reason: :facts_missing,
      recorded: %{outcome: nil, bundle_hash: nil},
      before: nil,
      after: nil,
      changed_rules: [],
      gaps: []
    }
  end

  defp id(nil, index), do: index
  defp id(id, _index), do: id

  defp require_facts(facts) when is_list(facts), do: {:ok, facts}
  defp require_facts(_facts), do: {:unreproducible, :facts_missing}

  # The string form is accepted because recordings are often stored as JSON. It is matched
  # against the closed outcome vocabulary; no atom is made from it.
  defp recorded_outcome(outcome) when is_atom(outcome) do
    case Outcome.validate(outcome) do
      {:ok, outcome} -> {:ok, outcome}
      :error -> {:unreproducible, :outcome_missing}
    end
  end

  defp recorded_outcome(outcome) when is_binary(outcome) do
    case Enum.find(Outcome.values(), &(Atom.to_string(&1) == outcome)) do
      nil -> {:unreproducible, :outcome_missing}
      outcome -> {:ok, outcome}
    end
  end

  defp recorded_outcome(_outcome), do: {:unreproducible, :outcome_missing}

  defp recorded_bundle(hash, bundles) when is_binary(hash) do
    case Map.fetch(bundles, hash) do
      {:ok, bundle} -> {:ok, bundle}
      :error -> {:unreproducible, :recorded_bundle_missing}
    end
  end

  defp recorded_bundle(_hash, _bundles), do: {:unreproducible, :bundle_hash_missing}

  defp baseline(bundle, facts, recorded_outcome) do
    case AshRules.evaluate(bundle, facts) do
      {:ok, %Result{overall: ^recorded_outcome} = result} ->
        {:ok, result}

      {:ok, %Result{overall: overall}} ->
        {:unreproducible, {:does_not_reproduce, overall}}

      {:error, error} ->
        {:unreproducible, {:recorded_bundle_refused, error}}
    end
  end

  # Facts whose predicate the candidate does not declare cannot be read by any of its rules
  # (the verifiers refuse a rule over an undeclared predicate), so they are left out rather
  # than refused.
  defp candidate(candidate, facts) do
    facts = Enum.filter(facts, &declared?(candidate.fact_schema, &1))

    case AshRules.evaluate(candidate, facts) do
      {:ok, result} -> {:ok, result}
      {:error, error} -> {:unreproducible, {:candidate_refused, error}}
    end
  end

  defp declared?(schema, {_subject, name, _value}) when is_binary(name) or is_atom(name),
    do: FactSchema.declares?(schema, name)

  # A malformed triple is kept, so the candidate refuses it by name.
  defp declared?(_schema, _triple), do: true

  # The candidate's rules that read a fact the recording could not hold.
  defp unrecorded_rules(candidate, recorded_bundle, result) do
    outcomes = Map.new(result.requirements, &{&1.rule_id, &1.outcome})

    Enum.flat_map(candidate.rules, fn rule ->
      case unrecorded(rule, recorded_bundle.fact_schema, Map.get(outcomes, rule.id)) do
        [] -> []
        predicates -> [%{rule_id: rule.id, predicates: predicates}]
      end
    end)
  end

  defp gaps(baseline, result, unrecorded) do
    before = Enum.group_by(baseline.requirements, & &1.gap)
    after_ = Enum.group_by(result.requirements, & &1.gap)

    (Map.keys(before) ++ Map.keys(after_))
    |> Enum.uniq()
    |> Enum.sort_by(&{is_nil(&1), &1})
    |> Enum.map(fn gap ->
      was = Map.get(before, gap, [])
      now = Map.get(after_, gap, [])
      unrecorded = Enum.filter(unrecorded, fn u -> Enum.any?(now, &(&1.rule_id == u.rule_id)) end)

      %{
        gap: gap,
        before: combined(baseline.combining, was),
        after: if(unrecorded == [], do: combined(result.combining, now)),
        changed_rules: if(unrecorded == [], do: changed_rules(was, now), else: []),
        unrecorded: unrecorded
      }
    end)
  end

  defp combined(_algorithm, []), do: nil

  defp combined(algorithm, requirements),
    do: Combining.combine(algorithm, Enum.map(requirements, & &1.outcome))

  # The predicates a rule reads that the recorded schema did not declare, unless the rule's
  # applicability reads only recorded predicates and decided it does not apply: its failure
  # conditions were never reached.
  defp unrecorded(%Rule{} = rule, schema, outcome) do
    in_applicability = unrecorded_names(rule.applicability, schema)

    if in_applicability == [] and outcome == :not_applicable do
      []
    else
      rule |> Rule.predicates() |> unrecorded_names(schema)
    end
  end

  defp unrecorded_names(predicates, schema) do
    predicates
    |> Enum.map(fn %Predicate{name: name} -> name end)
    |> Enum.reject(&FactSchema.declares?(schema, &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp changed_rules(was, now) do
    before = Map.new(was, &{&1.rule_id, &1.outcome})
    after_ = Map.new(now, &{&1.rule_id, &1.outcome})

    (Map.keys(before) ++ Map.keys(after_))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn rule_id ->
      b = Map.get(before, rule_id)
      a = Map.get(after_, rule_id)
      if b == a, do: [], else: [%{rule_id: rule_id, before: b, after: a}]
    end)
  end

  defp classify(before, after_, []) when before == after_, do: :unchanged

  defp classify(before, after_, _changed) when before in @passing and after_ in @passing,
    do: :still_passes

  defp classify(before, _after, _changed) when before in @passing, do: :now_fails
  defp classify(_before, _after, _changed), do: :changed
end
