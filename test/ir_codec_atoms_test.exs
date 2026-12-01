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
        predicate = Predicate.new(op, "customer", :status, :active)
        fact_types = %{status: Fact.new(:status, :atom, one_of: [:active])}

        assert {:ok, ^predicate} = Predicate.from_json(Predicate.to_json(predicate), fact_types)
      end
    end

    test "one_of values, atom values, dependencies and variables round-trip" do
      fact = Fact.new(:status, :atom, one_of: [:active, :suspended], dependencies: [:has_kyc])
      assert {:ok, ^fact} = Fact.from_json(Fact.to_json(fact))

      for value <- [:active, :suspended] do
        assert {:ok, ^value} = Fact.decode_value(fact, Atom.to_string(value))
      end

      assert {:ok, :suspended} = Fact.decode_value(:atom, "suspended")

      predicate = Predicate.new(:has, %Var{name: :account}, :status, :active)

      assert {:ok, ^predicate} =
               Predicate.from_json(Predicate.to_json(predicate), %{status: fact})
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
    # The vocabulary a bundle introduces has no allow-list, so it decodes on a node
    # that has never seen it (a dev node that loads modules lazily, say), through the
    # one baselined `Fact.open_name/1`.
    test "decode on a node where they are not atoms yet" do
      fresh = fn -> "open_name_#{System.unique_integer([:positive])}" end
      [name, value, dependency, variable, bare, atom_value] = for _ <- 1..6, do: fresh.()

      assert {:ok, %Fact{name: fact_name, one_of: [one_of], dependencies: [dep]}} =
               Fact.from_json(%{
                 "name" => name,
                 "type" => "atom",
                 "one_of" => [value],
                 "dependencies" => [dependency]
               })

      assert {Atom.to_string(fact_name), Atom.to_string(one_of), Atom.to_string(dep)} ==
               {name, value, dependency}

      assert {:ok, %Predicate{subject: %Var{name: var}}} =
               Predicate.from_json(
                 %{
                   "op" => "has",
                   "subject" => %{"var" => variable},
                   "name" => "status",
                   "value" => "active"
                 },
                 %{status: Fact.new(:status, :atom, one_of: [:active])}
               )

      assert Atom.to_string(var) == variable

      assert {:ok, %Predicate{name: bare_name}} =
               Predicate.from_json(%{
                 "op" => "has",
                 "subject" => "c",
                 "name" => bare,
                 "value" => 1
               })

      assert Atom.to_string(bare_name) == bare
      assert {:ok, decoded} = Fact.decode_literal(:atom, atom_value)
      assert Atom.to_string(decoded) == atom_value
    end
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

        # Subjects stay opaque on the wire (an atom subject comes back a string), so
        # the decoded bundle is compared on its schema, its canonical form and its
        # hash, and must be a fixed point from the first decode on.
        assert {:ok, %Bundle{} = decoded} = Ir.decode(Ir.encode!(bundle))
        assert decoded.fact_schema == bundle.fact_schema
        assert Ir.encode!(decoded) == Ir.encode!(bundle)
        assert decoded.content_hash == hash
        assert {:ok, ^decoded} = Ir.decode(Ir.encode!(decoded))
      end
    end

    test "the JSON bundle decodes under the same hash" do
      assert {:ok, %Bundle{} = bundle} = Ir.decode(@bundle_json)

      assert bundle.content_hash ==
               "8041f5390af6ded29f9cc15af68ca59c44f11d19adf74827ff58be0dfa02a0bc"

      assert {:ok, ^bundle} = Ir.decode(Ir.encode!(bundle))
    end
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
      {predicate.(%{"name" => unknown}), "predicate :#{unknown} is not in the fact schema"},
      {predicate.(%{"value" => unknown}),
       "value #{inspect(unknown)} is outside one_of [:active]"},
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
