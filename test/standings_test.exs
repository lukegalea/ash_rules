# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.StandingsTest do
  @moduledoc """
  The standing-query event contract, worked example by example: the full
  three-by-three transition table (unknown never folded into `in` or `out`),
  the missing-partition rule, and the `run/4` round trip. The
  randomized proof that diffs equal per-subject partition changes lives in
  `AshRules.StandingsPropertyTest`.
  """

  use ExUnit.Case, async: true

  alias AshRules.Evaluator.Set.Membership
  alias AshRules.Standings
  alias AshRules.Standings.Event
  alias AshRules.Standings.Query
  alias AshRules.TestSupport.RuleSets

  @schema RuleSets.Property.__bundle__().fact_schema

  defp membership(in_subjects, out_subjects, unknown_subjects) do
    %Membership{in: in_subjects, out: out_subjects, unknown: unknown_subjects}
  end

  defp single_event!(before, after_partition) do
    events = Standings.diff(before, after_partition)
    assert length(events) == 1, "expected one event, got #{inspect(events)}"
    hd(events)
  end

  describe "the transition table" do
    test "in -> out is :left" do
      event = single_event!(membership([:s], [], []), membership([], [:s], []))

      assert %Event{kind: :left, subject: :s, from: :in, to: :out} == event
    end

    test "in -> unknown is :became_unknown, never :left" do
      event = single_event!(membership([:s], [], []), membership([], [], [:s]))

      assert %Event{kind: :became_unknown, subject: :s, from: :in, to: :unknown} == event
    end

    test "out -> in is :entered" do
      event = single_event!(membership([], [:s], []), membership([:s], [], []))

      assert %Event{kind: :entered, subject: :s, from: :out, to: :in} == event
    end

    test "out -> unknown is :became_unknown" do
      event = single_event!(membership([], [:s], []), membership([], [], [:s]))

      assert %Event{kind: :became_unknown, subject: :s, from: :out, to: :unknown} == event
    end

    test "unknown -> in is :entered, carrying where it came from" do
      event = single_event!(membership([], [], [:s]), membership([:s], [], []))

      assert %Event{kind: :entered, subject: :s, from: :unknown, to: :in} == event
    end

    test "unknown -> out is :resolved_out — not :left (never in), not silence (not out)" do
      event = single_event!(membership([], [], [:s]), membership([], [:s], []))

      assert %Event{kind: :resolved_out, subject: :s, from: :unknown, to: :out} == event
    end

    test "unchanged verdicts produce no event" do
      assert [] == Standings.diff(membership([:s], [], []), membership([:s], [], []))
      assert [] == Standings.diff(membership([], [:s], []), membership([], [:s], []))
      assert [] == Standings.diff(membership([], [], [:s]), membership([], [], [:s]))
    end
  end

  describe "the missing-partition rule" do
    test "a subject absent from the after partition degrades to :became_unknown" do
      # The fact source shrank: no deciding fact is exactly the unknown
      # partition's meaning, so this is never :left.
      event = single_event!(membership([:s], [], []), membership([], [], []))

      assert %Event{kind: :became_unknown, subject: :s, from: :in, to: :unknown} == event
    end

    test "a subject absent from the before partition enters from unknown" do
      event = single_event!(membership([], [], []), membership([:s], [], []))

      assert %Event{kind: :entered, subject: :s, from: :unknown, to: :in} == event
    end

    test "two empty partitions diff to nothing" do
      assert [] == Standings.diff(membership([], [], []), membership([], [], []))
    end
  end

  test "a mixed diff yields one event per changed subject, sorted by subject" do
    before = membership([:s1, :s3], [:s2], [:s4, :s5])
    after_partition = membership([:s2, :s4], [:s1], [:s3, :s5])

    events = Standings.diff(before, after_partition)

    assert [
             %Event{subject: :s1},
             %Event{subject: :s2},
             %Event{subject: :s3},
             %Event{subject: :s4}
           ] =
             events

    assert [
             %{kind: :left, from: :in, to: :out},
             %{kind: :entered, from: :out, to: :in},
             %{kind: :became_unknown, from: :in, to: :unknown},
             %{kind: :entered, from: :unknown, to: :in}
           ] ==
             Enum.map(events, &Map.take(&1, [:kind, :from, :to]))

    # s5 stayed unknown: no event.
    refute Enum.any?(events, &(&1.subject == :s5))
  end

  describe "query identity" do
    defp predicates,
      do: [AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new(:s), :p_d, true)]

    test "the same expression yields the same hash" do
      {:ok, one} = Standings.query(@schema, predicates())
      {:ok, two} = Standings.query(@schema, predicates())

      assert one.hash == two.hash
      assert String.valid?(one.hash) and byte_size(one.hash) == 64
    end

    test "a different expression yields a different hash" do
      {:ok, one} = Standings.query(@schema, predicates())

      {:ok, two} =
        Standings.query(@schema, [
          AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new(:s), :p_d, false)
        ])

      refute one.hash == two.hash
    end

    test "opts carry the name and the hash override" do
      bundle_hash = RuleSets.Property.__bundle__().content_hash

      {:ok, query} =
        Standings.query(@schema, predicates(), name: "vendor roof work", hash: bundle_hash)

      assert %Query{name: "vendor roof work", hash: ^bundle_hash} = query
    end

    test "compilation refusals come back unchanged" do
      bad = [
        AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new(:a), :p_d, true),
        AshRules.Ir.Predicate.new(:has, AshRules.Ir.Var.new(:b), :p_d, true)
      ]

      assert {:error, message} = Standings.query(@schema, bad)
      assert message =~ "one subject variable"
    end
  end

  describe "evaluate" do
    test "derives the partition through the set evaluator" do
      {:ok, query} = Standings.query(@schema, predicates())

      assert {:ok, %Membership{in: [:s1], out: [], unknown: []}} =
               Standings.evaluate(query, [{:s1, :p_d, true}], [])
    end
  end

  describe "run — the standing-query round trip" do
    test "run returns the events and an empty list for an empty diff" do
      {:ok, query} = Standings.query(@schema, predicates())

      facts_before = [{:s1, :p_d, false}, {:s2, :p_d, false}]
      facts_after = [{:s1, :p_d, true}]

      assert {:ok, events} = Standings.run(query, facts_before, facts_after, tenant: :t1)

      assert [
               %Event{kind: :entered, subject: :s1, from: :out, to: :in},
               %Event{kind: :became_unknown, subject: :s2, from: :out, to: :unknown}
             ] == events

      assert {:ok, []} = Standings.run(query, facts_after, facts_after)
    end

    test "evaluation errors propagate" do
      {:ok, query} = Standings.query(@schema, predicates())

      assert {:error, message} = Standings.run(query, [{:s1, :not_in_schema, true}], [])
      assert message =~ "not in the fact schema"
    end

    test "an error in the after source propagates too" do
      {:ok, query} = Standings.query(@schema, predicates())

      assert {:error, message} = Standings.run(query, [], [{:s1, :not_in_schema, true}])
      assert message =~ "not in the fact schema"
    end
  end
end
