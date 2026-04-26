# IZI360 Markers — core/label_observer.rb
# Surveille les modifications des étiquettes dans SketchUp
# et synchronise avec les attributs des markers

module IZI360
  module Markers

    class LabelObserver < Sketchup::ModelObserver

      def onAfterComponentEdit(model)
        sync_labels(model)
      end

      def onTransactionCommit(model)
        sync_labels(model)
      end

      private

      def sync_labels(model)
        # Parcourir toutes les étiquettes IZI360
        model.active_entities.each do |e|
          next unless e.is_a?(Sketchup::Text)
          mid = e.get_attribute('IZI360_label', 'marker_id')
          next unless mid

          # Extraire le nom depuis le texte — format "[N] Nom"
          text = e.text.to_s.strip
          new_name = text.gsub(/^\[\d+\]\s*/, '').strip
          next if new_name.empty?

          # Trouver le marker correspondant
          marker = Marker.find_by_id(model, mid)
          next unless marker

          old_name = Marker.get_attr(marker, 'name')
          next if old_name == new_name

          # Mettre à jour le nom du marker
          model.start_operation('IZI360 Renommer marker', true)
          Marker.set_attr(marker, 'name', new_name)
          marker.name = new_name
          model.commit_operation

          puts "[IZI360] Marker renommé : '#{old_name}' → '#{new_name}'"
        end
      rescue => e
        # Ignorer les erreurs silencieusement
      end

    end

    # ── Activer l'observer ────────────────────────────────────
    def self.start_label_observer
      return if @label_observer
      @label_observer = LabelObserver.new
      Sketchup.active_model.add_observer(@label_observer)
    end

  end
end
