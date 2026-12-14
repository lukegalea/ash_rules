# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.DescribeTest do
  use ExUnit.Case, async: true

  alias AshRules.Describe
  alias AshRules.TestSupport.RuleSets

  doctest AshRules.Describe

  defp said(id, opts \\ []) do
    RuleSets.KYC
    |> AshRules.Info.bundle!()
    |> Describe.bundle(opts)
    |> Enum.find_value(fn {rule, sentences} -> if rule.id == id, do: sentences end)
  end

  test "a rule says when it applies, when it fails and what a missing fact does" do
    assert said("kyc.valid_required") == [
             ~s(Applies when "Customer lifecycle status" is active and "jurisdiction" is regulated.),
             ~s(Not met when "KYC verification result; no data means we cannot know" is not true.),
             ~s(No data on "Customer lifecycle status" counts as false.),
             ~s(No data on "jurisdiction" counts as false.),
             ~s(Cannot be decided while there is no data on ) <>
               ~s("KYC verification result; no data means we cannot know".)
           ]
  end

  test "a variable subject is named" do
    [applies, fails | _] = said("acct.balance_frozen")
    assert applies =~ ~s(for account, "owner" is customer)
    assert fails == ~s(Not met when for account, "balance" is not 0.)
  end

  test "what a person reads of a decoded bundle is what they read of the compiled one" do
    bundle = AshRules.Info.bundle!(RuleSets.KYC)
    {:ok, decoded} = bundle |> AshRules.Ir.encode!() |> AshRules.Ir.decode()

    sentences = fn bundle -> bundle |> Describe.bundle() |> Enum.map(&elem(&1, 1)) end
    assert sentences.(decoded) == sentences.(bundle)
  end

  test "a host translates by key, conditions first" do
    translate = fn
      :is, %{fact: fact, value: value}, _ -> "#{fact} vaut #{value}"
      :applies, %{conditions: conditions}, _ -> "S'applique quand #{conditions}."
      _key, _bindings, english -> english
    end

    assert "S'applique quand \"Customer lifecycle status\" vaut active" <> _ =
             hd(said("kyc.valid_required", translate: translate))
  end
end
