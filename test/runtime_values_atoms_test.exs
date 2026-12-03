# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.RuntimeValuesAtomsTest do
  # Not async: the atom-count assertions read a VM-wide counter, and a sync
  # module runs after every async one has finished.
  use ExUnit.Case, async: false

  alias AshRules.Ir
  alias AshRules.Ir.Fact

  # `tier` and `team` are `:atom` facts with no `one_of`, and `tier`'s absence is
  # unknown, so a present value that turned into a missing one would show. Their
  # values are strings, at runtime as in the bundle.
  @bundle_json %{
    "revision" => "1",
    "fact_schema_revision" => "1",
    "combining" => "deny_overrides",
    "fact_schema" => [
      %{"name" => "status", "type" => "atom", "one_of" => ["active", "closed"]},
      %{"name" => "tier", "type" => "atom", "missing" => "unknown"},
      %{"name" => "team", "type" => "atom"}
    ],
    "rules" => [
      %{
        "id" => "tier.has",
        "name" => "gold tier is a finding",
        "revision" => "1",
        "severity" => "low",
        "applicability" => [
          %{"op" => "has", "subject" => "customer", "name" => "status", "value" => "active"}
        ],
        "failure_conditions" => [
          %{"op" => "has", "subject" => "customer", "name" => "tier", "value" => "gold"}
        ],
        "outcome" => %{"outcome" => "noncompliant", "gap" => "tier.has"}
      },
      %{
        "id" => "tier.neg",
        "name" => "anything but gold tier is a finding",
        "revision" => "1",
        "severity" => "low",
        "applicability" => [
          %{"op" => "has", "subject" => "customer", "name" => "status", "value" => "active"}
        ],
        "failure_conditions" => [
          %{"op" => "neg", "subject" => "customer", "name" => "tier", "value" => "gold"}
        ],
        "outcome" => %{"outcome" => "noncompliant", "gap" => "tier.neg"}
      },
      %{
        "id" => "team.join",
        "name" => "x and y share a team",
        "revision" => "1",
        "severity" => "low",
        "message" => "x and y share team %{team}",
        "applicability" => [
          %{"op" => "has", "subject" => "x", "name" => "team", "value" => %{"var" => "team"}}
        ],
        "failure_conditions" => [
          %{"op" => "has", "subject" => "y", "name" => "team", "value" => %{"var" => "team"}}
        ],
        "outcome" => %{"outcome" => "noncompliant", "gap" => "team.join"}
      }
    ]
  }

  setup_all do
    {:ok, bundle} = Ir.decode(@bundle_json)
    %{bundle: bundle, schema: Map.new(bundle.fact_schema.facts, &{&1.name, &1})}
  end

  defp fresh, do: "runtime_value_#{System.unique_integer([:positive])}"

  defp evaluators do
    if Code.ensure_loaded?(Wongi.Engine),
      do: [AshRules.Evaluator.Direct, AshRules.Evaluator.Wongi],
      else: [AshRules.Evaluator.Direct]
  end

  defp decode!(schema, {subject, name, value}) do
    {:ok, decoded} = Fact.decode_value(Map.fetch!(schema, name), value)
    {subject, name, decoded}
  end

  defp outcomes(result),
    do: Map.new(result.requirements, &{&1.rule_id, {&1.outcome, &1.message}})

  describe "decode_value/2" do
    test "checks one_of values and refuses anything else", %{schema: schema} do
      assert {:ok, "active"} = Fact.decode_value(schema["status"], "active")
      assert {:error, message} = Fact.decode_value(schema["status"], "suspended_" <> fresh())
      assert message =~ ~s(is outside one_of ["active", "closed"])
    end

    test "keeps the value of an :atom fact a string", %{schema: schema} do
      name = fresh()

      for fact <- [schema["tier"], :atom] do
        assert {:ok, "gold"} = Fact.decode_value(fact, "gold")
        assert {:ok, ^name} = Fact.decode_value(fact, name)
      end
    end

    test "converts an atom given for an :atom fact to its string", %{schema: schema} do
      assert {:ok, "gold"} = Fact.decode_value(schema["tier"], :gold)
      assert {:ok, "active"} = Fact.decode_value(schema["status"], :active)
      assert {:ok, true} = Fact.decode_value(schema["tier"], true)
    end
  end

  describe "evaluation over fresh values" do
    test "has and neg on a fresh value: present with another value, never missing",
         %{bundle: bundle, schema: schema} do
      raw = [{"customer", "status", "active"}, {"customer", "tier", fresh()}]
      facts = Enum.map(raw, &decode!(schema, &1))

      for evaluator <- evaluators() do
        {:ok, result} = AshRules.evaluate(bundle, facts, evaluator: evaluator)
        outcomes = outcomes(result)

        assert {:compliant, _} = outcomes["tier.has"]
        assert {:noncompliant, _} = outcomes["tier.neg"]
        assert result.missing_facts == []
      end

      # The same rules with the fact absent are unknown.
      {:ok, absent} = AshRules.evaluate(bundle, Enum.take(facts, 1))
      assert {:unknown, _} = outcomes(absent)["tier.has"]
    end

    test "a join on a fresh value across two facts", %{bundle: bundle, schema: schema} do
      [shared, other] = [fresh(), fresh()]

      same = Enum.map([{"x", "team", shared}, {"y", "team", shared}], &decode!(schema, &1))
      differ = Enum.map([{"x", "team", shared}, {"y", "team", other}], &decode!(schema, &1))

      for evaluator <- evaluators() do
        {:ok, joined} = AshRules.evaluate(bundle, same, evaluator: evaluator)
        assert outcomes(joined)["team.join"] == {:noncompliant, "x and y share team #{shared}"}
        assert [%{bindings: [%{"team" => ^shared}]}] = AshRules.Result.findings(joined)

        {:ok, apart} = AshRules.evaluate(bundle, differ, evaluator: evaluator)
        assert {:compliant, _} = outcomes(apart)["team.join"]
      end
    end

    test "atom predicate names and atom values given as facts are held as strings",
         %{bundle: bundle} do
      as_atoms = [{"customer", :status, :active}, {"customer", :tier, :gold}]
      as_strings = [{"customer", "status", "active"}, {"customer", "tier", "gold"}]

      assert {:ok, memory} = AshRules.Facts.prepare(bundle, as_atoms)
      assert MapSet.to_list(memory.triples) == Enum.sort(as_strings)

      for evaluator <- evaluators() do
        assert AshRules.evaluate(bundle, as_atoms, evaluator: evaluator) ==
                 AshRules.evaluate(bundle, as_strings, evaluator: evaluator)
      end
    end
  end

  describe "runtime decoding" do
    test "creates no atoms", %{bundle: bundle, schema: schema} do
      run = fn names ->
        for name <- names do
          assert {:ok, ^name} = Fact.decode_value(schema["tier"], name)
          assert {:ok, ^name} = Fact.decode_value(:atom, name)
          assert {:error, _} = Fact.decode_value(schema["status"], name)
        end

        facts =
          Enum.flat_map(names, fn name ->
            [{"customer", "status", "active"}, {"customer", "tier", name}, {"x", "team", name}]
          end)
          |> Enum.map(&decode!(schema, &1))

        for evaluator <- evaluators() do
          assert {:ok, _} = AshRules.evaluate(bundle, facts, evaluator: evaluator)
        end
      end

      # Once to load every module the path passes through: loading a module adds
      # its own atoms, which is not what this measures.
      run.([fresh()])

      # The atom count is VM-wide, and another process (the test formatter, the
      # logger) can load a module mid-measurement. Decoding that made atoms would
      # add one per value on every attempt, so one clean attempt out of three is
      # proof.
      attempts =
        for _attempt <- 1..3 do
          names = for _ <- 1..100, do: fresh()
          before = :erlang.system_info(:atom_count)
          run.(names)
          delta = :erlang.system_info(:atom_count) - before

          for name <- names do
            assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
          end

          delta
        end

      assert 0 in attempts, "atom count grew on every attempt: #{inspect(attempts)}"
    end
  end
end
