# IZI360 Markers — main.rb
# Point d'entrée principal de l'extension

require 'sketchup'
require 'json'
require 'net/http'
require 'net/https'
require 'tempfile'

# Charger les modules dans l'ordre
dir = File.dirname(__FILE__)
require File.join(dir, 'core',  'marker')
require File.join(dir, 'core',  'link')
require File.join(dir, 'core',  'label_observer')
require File.join(dir, 'core',  'floorplan')
require File.join(dir, 'core',  'exporter')
require File.join(dir, 'tools', 'place_tool')
require File.join(dir, 'tools', 'link_tool')
require File.join(dir, 'ui',    'panel')

module IZI360
  module Markers

    BACKEND_URL         = 'https://izi360-backend-694882487700.europe-west1.run.app' unless defined?(BACKEND_URL)
    IZI360_ACCOUNT_URL  = 'https://lc360-5d3e9.web.app' unless defined?(IZI360_ACCOUNT_URL)
    DICT_NAME           = 'IZI360_marker' unless defined?(DICT_NAME)
    MARKER_DEF_NAME     = 'IZI360_Marker' unless defined?(MARKER_DEF_NAME)
    ACTIVATION_KEY_PREF = 'IZI360_activation_key' unless defined?(ACTIVATION_KEY_PREF)

    def self.activation_key
      Sketchup.read_default('IZI360', ACTIVATION_KEY_PREF, nil)
    end

    def self.save_activation_key(key)
      Sketchup.write_default('IZI360', ACTIVATION_KEY_PREF, key)
    end

    # ── Menu — chargé une seule fois via variable module ─────────
    unless @menu_loaded
      @menu_loaded = true

      UI.menu('Extensions').add_submenu('IZI360 Markers').tap do |menu|
        menu.add_item('📍 Placer un marker') {
          check_key_then { Sketchup.active_model.tools.push_tool(PlaceTool.new) }
        }
        menu.add_item('🔗 Relier deux markers') {
          check_key_then { Sketchup.active_model.tools.push_tool(LinkTool.new) }
        }
        menu.add_separator
        menu.add_item('⚙️ Propriétés du marker sélectionné') {
          check_key_then { Panel.show_properties }
        }
        menu.add_item('🗑 Supprimer les liens du marker sélectionné') {
          check_key_then { Link.delete_links_from_selected }
        }
        menu.add_separator
        menu.add_item('🚀 Exporter la visite vers IZI360') {
          check_key_then { Exporter.run }
        }
        menu.add_item('🗺 Actualiser le plan uniquement') {
          check_key_then { Exporter.refresh_floorplan }
        }
        menu.add_separator
        menu.add_item('🔑 Saisir ma clé d\'activation') {
          ask_activation_key
        }
      end

      start_label_observer
    end

    # ── Vérification clé ─────────────────────────────────────────
    def self.check_key_then(&block)
      key = activation_key
      if key.nil? || key.strip.empty?
        ask_activation_key
        return
      end
      block.call
    end

    def self.ask_activation_key
      results = UI.inputbox(
        ['Clé d\'activation IZI360'],
        [activation_key.to_s],
        'IZI360 — Clé d\'activation'
      )
      return unless results
      key = results[0].strip
      if key.empty? || !key.start_with?('sk_')
        UI.messagebox("Clé invalide. Elle doit commencer par 'sk_'.\nTrouvez votre clé sur #{IZI360_ACCOUNT_URL}/account")
        return
      end
      save_activation_key(key)
      UI.messagebox('✓ Clé enregistrée !')
    end

  end
end
