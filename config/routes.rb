# frozen_string_literal: true

VzekcVerlosung::Engine.routes.draw do
  get "/has-new-content" => "new_content#index"
  get "/examples" => "examples#index"
  get "/users/:username" => "user_stats#show", :constraints => { username: RouteFormat.username }
  get "/history" => "lottery_history#index"
  get "/history/stats" => "lottery_history#stats"
  get "/history/leaderboard" => "lottery_history#leaderboard"
  get "/history/leaderboard/:kind/:username" => "lottery_history#details",
      :constraints => {
        kind: /lotteries|tickets|wins|uncollected/,
        username: RouteFormat.username,
      }
  get "/history/packets" => "lottery_history#packets"
  get "/history/lotteries" => "lottery_history#lotteries"
  get "/active" => "active_lotteries#index"
  get "/active-donations" => "active_donations#index"
  post "/lotteries" => "lotteries#create"
  get "/lotteries/:topic_id/packets" => "lotteries#packets"
  put "/lotteries/:topic_id/end-early" => "lotteries#end_early"
  put "/lotteries/:topic_id/end-date" => "lotteries#change_end_date"
  get "/lotteries/:topic_id/drawing-data" => "lotteries#drawing_data"
  post "/lotteries/:topic_id/draw" => "lotteries#draw"
  post "/lotteries/:topic_id/draw-manual" => "lotteries#draw_manual"
  get "/lotteries/:topic_id/results.json" => "lotteries#results"
  put "/lotteries/:topic_id/silence-reminders" => "lotteries#silence_reminders"
  post "/lotteries/:topic_id/reset" => "lotteries#reset_lottery"

  post "/tickets" => "tickets#create"
  delete "/tickets/:post_id" => "tickets#destroy"
  get "/tickets/packet-status/:post_id" => "tickets#packet_status"
  post "/packets/:post_id/mark-collected" => "tickets#mark_collected"
  post "/packets/:post_id/mark-shipped" => "tickets#mark_shipped"
  post "/packets/:post_id/mark-handed-over" => "tickets#mark_handed_over"
  post "/packets/:post_id/mark-unclaimed" => "tickets#mark_unclaimed"
  post "/packets/:post_id/transfer" => "tickets#transfer"
  post "/packets/:post_id/create-erhaltungsbericht" => "tickets#create_erhaltungsbericht"
  get "/packets/:post_id/erhaltungsbericht-draft" => "tickets#erhaltungsbericht_draft"
  get "/packets/:post_id/relottery-draft" => "tickets#relottery_draft"
  put "/packets/:post_id/note" => "tickets#update_note"
  put "/packets/:post_id/toggle-notifications" => "tickets#toggle_notifications"
  put "/packets/:post_id/erhaltungsbericht-required" => "tickets#set_erhaltungsbericht_required"
  get "/packets/:post_id/erhaltungsbericht-reminders" => "tickets#erhaltungsbericht_reminders"
  put "/packets/:post_id/erhaltungsbericht-reminders" =>
        "tickets#update_erhaltungsbericht_reminders"

  # Donation routes
  post "/donations" => "donations#create"
  post "/donations/import-email" => "donations#import_email"
  post "/herold/actions/donation-offer" => "herold_app#donation_offer"
  post "/herold/actions/donation-reply/:form" => "herold_app#donation_reply",
       :constraints => {
         form: /formal|informal/,
       }
  get "/donations/pending" => "donations#pending"
  get "/donations/:id" => "donations#show"
  put "/donations/:id/publish" => "donations#publish"
  put "/donations/:id/close" => "donations#close"

  # Donation merch packet routes
  put "/donations/:donation_id/merch-packet" => "donations#update_merch_packet"
  post "/donations/:donation_id/merch-packet" => "donations#create_merch_packet"
  delete "/donations/:donation_id/merch-packet" => "donations#destroy_merch_packet"

  # Pickup offer routes
  post "/donations/:donation_id/pickup-offers" => "pickup_offers#create"
  delete "/pickup-offers/:id" => "pickup_offers#destroy"
  get "/donations/:donation_id/pickup-offers" => "pickup_offers#index"
  put "/pickup-offers/:id/assign" => "pickup_offers#assign"
  put "/donations/:donation_id/auto-assign" => "pickup_offers#auto_assign"
  put "/pickup-offers/:id/mark-picked-up" => "pickup_offers#mark_picked_up"

  # Lottery interest routes
  post "/donations/:donation_id/lottery-interests" => "lottery_interests#create"
  delete "/lottery-interests/:id" => "lottery_interests#destroy"
  get "/donations/:donation_id/lottery-interests" => "lottery_interests#index"

  # Onsite lottery event routes
  get "/onsite-lottery-events/current" => "onsite_lottery_events#current"
  post "/onsite-lottery-events" => "onsite_lottery_events#create"
  post "/donations/:donation_id/assign-onsite-lottery" => "onsite_lottery_events#assign_donation"

  # My lotteries (owner dashboard)
  get "/my-lotteries/active" => "my_lotteries#active"
  get "/my-lotteries" => "my_lotteries#index"

  # Merch packet routes
  get "/merch-packets" => "merch_packets#index"
  get "/merch-packets/stats" => "merch_packets#stats"
  post "/merch-packets" => "merch_packets#create"
  put "/merch-packets/:id" => "merch_packets#update"
  put "/merch-packets/:id/ship" => "merch_packets#ship"
  delete "/merch-packets/:id" => "merch_packets#destroy"

  # Notification logs routes
  get "/admin/notification-logs" => "notification_logs#admin_index"
  get "/users/:username/notification-logs" => "notification_logs#user_index",
      :constraints => {
        username: RouteFormat.username,
      }
end

Discourse::Application.routes.draw do
  # Ember page route — serves the Discourse app shell so the client-side
  # Ember route can take over.  Needed because PM links trigger full page
  # loads and the engine mount would swallow unmatched paths.
  get "silence-reminders/:topic_id" => "vzekc_verlosung/lotteries#silence_reminders_page"
  get "my-lotteries" => "vzekc_verlosung/my_lotteries#page"
  get "erhaltungsbericht-schreiben/:post_id" => "vzekc_verlosung/tickets#erhaltungsbericht_page"
  get "erhaltungsbericht-pausieren/:post_id" => "vzekc_verlosung/tickets#erhaltungsbericht_page"
  get "spende-aus-email/:token" => "vzekc_verlosung/herold_app#handoff_page"
  get ".well-known/herold-app.json" => "vzekc_verlosung/herold_app#manifest",
      :defaults => {
        format: :json,
      }

  mount ::VzekcVerlosung::Engine, at: "vzekc-verlosung"
end
