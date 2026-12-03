# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.IrCodecAtomsTest do
  # Not async: the atom-count assertions read a VM-wide counter, and a sync
  # module runs after every async one has finished.
  use ExUnit.Case, async: false

  alias AshRules.Ir
  alias AshRules.Ir.{Bundle, Fact, Predicate, Var}
  alias AshRules.TestSupport.RuleSets.{KYC, KYCPermitOverrides, Property}

  @schema_json [
    %{"name" => "status", "type" => "atom", "one_of" => ["active"], "missing" => "false"},
    %{"name" => "has_kyc", "type" => "boolean", "missing" => "unknown"}
  ]

  @rule_json %{
    "id" => "kyc.required",
    "name" => "KYC required",
    "revision" => "2",
    "severity" => "high",
    "applicability" => [
      %{"op" => "has", "subject" => "customer", "name" => "status", "value" => "active"}
    ],
    "failure_conditions" => [
      %{"op" => "neg", "subject" => "customer", "name" => "has_kyc", "value" => true}
    ],
    "outcome" => %{"outcome" => "noncompliant", "gap" => "kyc.required"},
    "controls" => ["KYC-01"],
    "evidence" => [],
    "message" => "customer needs KYC"
  }

  @bundle_json %{
    "revision" => "7",
    "fact_schema_revision" => "3",
    "combining" => "deny_overrides",
    "fact_schema" => @schema_json,
    "rules" => [@rule_json]
  }

  describe "the closed vocabularies" do
    test "every type, cardinality and missing value round-trips" do
      for type <- Fact.types(),
          cardinality <- Fact.cardinalities(),
          missing <- Fact.missing_values() do
        fact = Fact.new(:status, type, cardinality: cardinality, missing: missing)

        assert {:ok, decoded} = Fact.from_json(Fact.to_json(fact))
        assert decoded == fact
        assert Fact.to_json(decoded) == Fact.to_json(fact)
      end
    end

    test "the default cardinality and missing are unchanged" do
      assert {:ok, %Fact{cardinality: :one, missing: false}} =
               Fact.from_json(%{"name" => "status", "type" => "atom"})
    end

    test "every combining algorithm and every assertable outcome round-trips" do
      for combining <- AshRules.Combining.algorithms(),
          outcome <- AshRules.Ir.OutcomeDeclaration.allowed() do
        json =
          @bundle_json
          |> Map.put("combining", Atom.to_string(combining))
          |> put_in(["rules"], [
            put_in(@rule_json, ["outcome", "outcome"], Atom.to_string(outcome))
          ])

        assert {:ok, %Bundle{combining: ^combining, rules: [rule]} = bundle} = Ir.decode(json)
        assert rule.outcome.outcome == outcome
        assert {:ok, ^bundle} = Ir.decode(Ir.encode!(bundle))
      end

      assert {:ok, %Bundle{combining: :deny_overrides}} =
               Ir.decode(Map.delete(@bundle_json, "combining"))
    end

    test "every predicate op round-trips" do
      for op <- [:has, :neg] do
        predicate = Predicate.new(op, "customer", :status, "active")
        fact_types = %{"status" => Fact.new(:status, :atom, one_of: [:active])}

        assert {:ok, ^predicate} = Predicate.from_json(Predicate.to_json(predicate), fact_types)
      end
    end

    test "one_of values, atom values, dependencies and variables round-trip as strings" do
      fact = Fact.new(:status, :atom, one_of: [:active, :suspended], dependencies: [:has_kyc])

      assert %Fact{name: "status", one_of: ["active", "suspended"], dependencies: ["has_kyc"]} =
               fact

      assert {:ok, ^fact} = Fact.from_json(Fact.to_json(fact))

      for value <- ["active", "suspended"] do
        assert {:ok, ^value} = Fact.decode_value(fact, value)
      end

      assert {:ok, "suspended"} = Fact.decode_value(:atom, "suspended")

      predicate = Predicate.new(:has, Var.new(:account), :status, "active")
      assert %Predicate{name: "status", subject: %Var{name: "account"}} = predicate

      assert {:ok, ^predicate} =
               Predicate.from_json(Predicate.to_json(predicate), %{"status" => fact})
    end

    test "a string one_of on a :string fact round-trips and is checked" do
      fact = Fact.new(:answer, :string, one_of: ["yes", "no"])
      assert {:ok, ^fact} = Fact.from_json(Fact.to_json(fact))
      assert {:ok, "yes"} = Fact.decode_value(fact, "yes")
      assert {:error, message} = Fact.decode_value(fact, "maybe")
      assert message =~ ~s(is outside one_of ["yes", "no"])
    end
  end

  describe "unknown closed names" do
    test "are refused with an explicit error, never a crash or a default" do
      unknown = "never_an_atom_#{System.unique_integer([:positive])}"

      for {input, message} <- refusals(unknown) do
        assert {:error, error} = decode(input)
        assert error =~ message, "#{inspect(input)} -> #{inspect(error)}"
      end
    end

    test "create no atoms" do
      # Once to load every module the refusals pass through: loading a module adds
      # its own atoms, which is not what this measures.
      warm = "never_an_atom_#{System.unique_integer([:positive])}"
      Enum.each(refusals(warm), fn {input, _message} -> {:error, _} = decode(input) end)

      # The atom count is VM-wide, and another process (the test formatter, the
      # logger) can load a module mid-measurement. A codec that made atoms would add
      # one per input on every attempt, so one clean attempt out of three is proof.
      attempts =
        for _attempt <- 1..3 do
          unknowns =
            for _ <- 1..20, do: "never_an_atom_#{System.unique_integer([:positive])}"

          before = :erlang.system_info(:atom_count)

          for unknown <- unknowns, {input, _message} <- refusals(unknown) do
            assert {:error, _} = decode(input)
          end

          delta = :erlang.system_info(:atom_count) - before

          for unknown <- unknowns do
            assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end
          end

          delta
        end

      assert 0 in attempts, "atom count grew on every attempt: #{inspect(attempts)}"
    end
  end

  describe "open names" do
    test "decode to strings and make no atoms" do
      fresh = fn -> "open_name_#{System.unique_integer([:positive])}" end
      [name, value, dependency, variable, bare, atom_value] = names = for _ <- 1..6, do: fresh.()

      assert {:ok, %Fact{name: ^name, one_of: [^value], dependencies: [^dependency]}} =
               Fact.from_json(%{
                 "name" => name,
                 "type" => "atom",
                 "one_of" => [value],
                 "dependencies" => [dependency]
               })

      status = Fact.new(:status, :atom)

      assert {:ok, %Predicate{subject: %Var{name: ^variable}, value: ^atom_value}} =
               Predicate.from_json(
                 %{
                   "op" => "has",
                   "subject" => %{"var" => variable},
                   "name" => "status",
                   "value" => atom_value
                 },
                 %{"status" => status}
               )

      assert {:ok, %Predicate{name: ^bare}} =
               Predicate.from_json(%{
                 "op" => "has",
                 "subject" => "c",
                 "name" => bare,
                 "value" => 1
               })

      for name <- names do
        assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      end
    end

    test "decoding and evaluating fresh names leaves the atom count flat" do
      # Once to load every module the path passes through: loading a module adds its
      # own atoms, which is not what this measures.
      decode_and_evaluate(fresh_names(1))

      # The atom count is VM-wide, and another process (the test formatter, the
      # logger) can load a module mid-measurement. A codec that made atoms would add
      # them on every attempt, so one clean attempt out of three is proof.
      attempts =
        for _attempt <- 1..3 do
          names = fresh_names(100)
          before = :erlang.system_info(:atom_count)
          decode_and_evaluate(names)
          delta = :erlang.system_info(:atom_count) - before

          for name <- names do
            assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
          end

          delta
        end

      assert 0 in attempts, "atom count grew on every attempt: #{inspect(attempts)}"
    end
  end

  defp fresh_names(count),
    do: for(_ <- 1..count, do: "fresh_#{System.unique_integer([:positive])}")

  # One bundle per name, whose fact name, one_of value, dependency, variable name and
  # `:atom` literal are all that name, decoded and evaluated by every evaluator over
  # facts that use it.
  defp decode_and_evaluate(names) do
    for name <- names do
      json = %{
        "fact_schema" => [
          %{"name" => name, "type" => "atom", "one_of" => [name], "dependencies" => [name]},
          %{"name" => "tag", "type" => "atom"}
        ],
        "rules" => [
          %{
            "id" => "fresh",
            "name" => "fresh",
            "severity" => "low",
            "message" => "%{#{name}}",
            "applicability" => [
              %{"op" => "has", "subject" => %{"var" => name}, "name" => name, "value" => name}
            ],
            "failure_conditions" => [
              %{"op" => "neg", "subject" => %{"var" => name}, "name" => "tag", "value" => name}
            ],
            "outcome" => %{"outcome" => "noncompliant", "gap" => "fresh"}
          }
        ]
      }

      assert {:ok, bundle} = Ir.decode(Jason.encode!(json))

      for evaluator <- evaluators() do
        assert {:ok, result} =
                 AshRules.evaluate(bundle, [{"s", name, name}, {"s", "tag", "other_#{name}"}],
                   evaluator: evaluator
                 )

        assert [%{outcome: :noncompliant, message: "s", bindings: [%{^name => "s"}]}] =
                 result.requirements
      end
    end
  end

  defp evaluators do
    if Code.ensure_loaded?(Wongi.Engine),
      do: [AshRules.Evaluator.Direct, AshRules.Evaluator.Wongi],
      else: [AshRules.Evaluator.Direct]
  end

  describe "existing fixtures" do
    # Content hashes taken on main before the codec stopped creating atoms. They are
    # the auditable identity of each bundle: a change to any of them is a change to
    # what an evaluation result pins.
    @pinned %{
      KYC => "69d978a4eab6eef2dae44a49729a7885161b5c438a56689d5bf29ec3bc77e2a6",
      KYCPermitOverrides => "cfb425edfd11470b8be8ad92bc42bfa1e14a7fa588ec759cfaeae878394058b4",
      Property => "a24b59f628a41bc53aeb719f65dcb1f7746db68bda4f5afc1105aa2ee2f32df4"
    }

    test "the compiled rule sets decode to the same terms, under the same hashes" do
      for {module, hash} <- @pinned do
        bundle = module.__bundle__()
        assert bundle.content_hash == hash

        # Term for term. Subjects are opaque and travel as JSON, so an atom subject
        # comes back a string; nothing else differs.
        assert Ir.decode(Ir.encode!(bundle)) == {:ok, json_subjects(bundle)}
        assert {:ok, %Bundle{content_hash: ^hash}} = Ir.decode(Ir.encode!(bundle))
      end
    end

    test "the JSON bundle decodes under the same hash" do
      assert {:ok, %Bundle{} = bundle} = Ir.decode(@bundle_json)

      assert bundle.content_hash ==
               "8041f5390af6ded29f9cc15af68ca59c44f11d19adf74827ff58be0dfa02a0bc"

      assert {:ok, ^bundle} = Ir.decode(Ir.encode!(bundle))
    end
  end

  defp json_subjects(%Bundle{} = bundle) do
    subject = fn
      %Var{} = var -> var
      atom when is_atom(atom) and atom not in [nil, true, false] -> Atom.to_string(atom)
      other -> other
    end

    predicates =
      &Enum.map(&1, fn predicate -> %{predicate | subject: subject.(predicate.subject)} end)

    %{
      bundle
      | rules:
          Enum.map(bundle.rules, fn rule ->
            %{
              rule
              | applicability: predicates.(rule.applicability),
                failure_conditions: predicates.(rule.failure_conditions)
            }
          end)
    }
  end

  # One malformed input per place the codec reads a closed name, or resolves a name
  # against the fact schema, with the refusal it gives.
  defp refusals(unknown) do
    fact = fn overrides ->
      {:fact, Map.merge(%{"name" => "status", "type" => "atom"}, overrides)}
    end

    predicate = fn overrides ->
      rule =
        put_in(@rule_json, ["applicability"], [
          Map.merge(
            %{"op" => "has", "subject" => "customer", "name" => "status", "value" => "active"},
            overrides
          )
        ])

      {:bundle, %{@bundle_json | "rules" => [rule]}}
    end

    [
      {fact.(%{"type" => unknown}), "type #{inspect(unknown)} is not one of"},
      {fact.(%{"cardinality" => unknown}), "cardinality #{inspect(unknown)} is not one of"},
      {fact.(%{"missing" => unknown}), "missing #{inspect(unknown)} is not one of"},
      {predicate.(%{"name" => unknown}),
       "predicate #{inspect(unknown)} is not in the fact schema"},
      {predicate.(%{"value" => unknown}),
       ~s(value #{inspect(unknown)} is outside one_of ["active"])},
      {{:bundle, %{@bundle_json | "combining" => unknown}},
       "combining #{inspect(unknown)} is not one of"},
      {{:bundle,
        put_in(@bundle_json, ["rules"], [put_in(@rule_json, ["outcome", "outcome"], unknown)])},
       "unknown outcome #{inspect(unknown)}"}
    ]
  end

  defp decode({:fact, json}), do: Fact.from_json(json)
  defp decode({:bundle, json}), do: Ir.decode(json)
end
