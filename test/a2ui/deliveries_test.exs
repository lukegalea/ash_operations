if Code.ensure_loaded?(AshA2ui.Standalone) do
  defmodule AshOperations.A2ui.DeliveriesTest do
    use ExUnit.Case, async: true

    alias AshOperations.A2ui
    alias AshOperations.A2ui.Deliveries
    alias AshOperations.Test.DeliveriesUI
    alias AshOperations.Test.Delivery
    alias AshOperations.Test.ReadOnlyDeliveriesUI

    @moduletag :a2ui

    setup do
      provider = "surface-#{System.unique_integer([:positive])}"

      for {key, verdict} <- [{"e1", :valid}, {"e2", :valid}, {"e3", :invalid}] do
        Delivery
        |> Ash.Changeset.for_create(:record, %{
          provider: provider,
          dedup_key: "#{provider}-#{key}",
          subject_id: "sub-#{key}",
          event_type: "item.changed",
          signature_verdict: verdict
        })
        |> Ash.create!()
      end

      %{provider: provider}
    end

    defp json(term), do: term |> Jason.encode!() |> Jason.decode!()

    defp component_ids(messages) do
      messages
      |> json()
      |> inspect(limit: :infinity)
    end

    defp components(messages) do
      messages |> json() |> Enum.flat_map(&(get_in(&1, ["createSurface", "components"]) || []))
    end

    defp card?(%{"id" => "detail_delivery_detail" <> _}), do: true
    defp card?(_), do: false

    defp fields_of(card),
      do: card |> Enum.filter(&String.contains?(&1["id"], "_field_")) |> Enum.sort_by(& &1["id"])

    test "the surface compiles and builds" do
      messages = AshA2ui.Info.build_surface(DeliveriesUI, authorize?: false)

      assert is_list(messages) and messages != []
      text = component_ids(messages)

      assert text =~ "Webhook deliveries"
      assert text =~ "Signature"
      assert text =~ "Delivery id"
      assert text =~ "Reconcile now"
    end

    test "the table payload carries the delivery rows", %{provider: provider} do
      data = AshA2ui.Info.build_data_model(DeliveriesUI, authorize?: false) |> json()
      text = inspect(data, limit: :infinity)

      assert text =~ provider
      assert text =~ "sub-e1"
      assert text =~ "item.changed"
      assert text =~ "invalid"
    end

    test "the query allowlists the declared filters and sort only" do
      view = AshA2ui.ResolvedView.resolve(DeliveriesUI)
      query = view.query

      assert Enum.sort(query.filters) == [:event_type, :provider, :signature_verdict, :state]
      assert query.sortable == [:received_at]
      assert query.search_fields == [:dedup_key, :subject_id]
    end

    test "the report component runs volume_report", %{provider: provider} do
      view = AshA2ui.ResolvedView.resolve(DeliveriesUI)
      assert [%{action: :volume_report, fields: fields}] = view.reports
      assert fields == [:provider, :signature_verdict, :deliveries]

      rows =
        Delivery
        |> Ash.ActionInput.for_action(:volume_report, %{})
        |> Ash.run_action!()
        |> Enum.filter(&(&1.provider == provider))

      assert Enum.map(rows, & &1.deliveries) |> Enum.sum() == 3
    end

    test "the reconcile row action is only on the surface when named" do
      with_action = AshA2ui.ResolvedView.resolve(DeliveriesUI)
      without = AshA2ui.ResolvedView.resolve(ReadOnlyDeliveriesUI)

      assert inspect(with_action) =~ "reconcile_now"
      refute inspect(without) =~ "reconcile_now"
    end

    describe "the detail card says what it is for while no delivery is chosen" do
      @text "Choose a delivery to see it here."

      test "the option is declared only where ash_a2ui knows it" do
        assert Deliveries.no_record_text_options(false) == []

        assert [{:no_record_text, _, [@text]}] = Deliveries.no_record_text_options(true)
      end

      test "the installed ash_a2ui decides" do
        assert A2ui.no_record_text?() ==
                 Map.has_key?(struct(AshA2ui.Component), :no_record_text)
      end

      test "the basic catalog draws the fields as before" do
        refute AshA2ui.Info.build_surface(DeliveriesUI, authorize?: false, catalog: :basic)
               |> json()
               |> inspect(limit: :infinity) =~ @text
      end

      test "the surface carries the text and nothing else in it changed" do
        opts = [authorize?: false, catalog: :admin_v1]
        payload = AshA2ui.Info.build_surface(DeliveriesUI, opts)

        if A2ui.no_record_text?() do
          view = AshA2ui.ResolvedView.resolve(DeliveriesUI, opts)

          assert [%{context: :delivery, component: %{no_record_text: @text}}] = view.details

          plain = %{
            view
            | details: Enum.map(view.details, &put_in(&1.component.no_record_text, nil))
          }

          assert payload |> json() |> inspect(limit: :infinity) =~ @text
          assert Enum.any?(components(payload), &(&1["component"] == "chosenRecord"))

          without = AshA2ui.Encoder.encode_surface(plain, [], opts)
          refute Enum.any?(components(without), &(&1["component"] == "chosenRecord"))
          refute without |> json() |> inspect(limit: :infinity) =~ @text

          # Only the card that was given the text differs: the same components stand around it
          # and its fields are the same ones.
          {card, rest} = Enum.split_with(components(payload), &card?/1)
          {plain_card, plain_rest} = Enum.split_with(components(without), &card?/1)
          assert rest == plain_rest
          assert fields_of(card) == fields_of(plain_card)
        else
          refute payload |> json() |> inspect(limit: :infinity) =~ @text
          refute Enum.any?(components(payload), &(&1["component"] == "chosenRecord"))
        end
      end
    end
  end
end
