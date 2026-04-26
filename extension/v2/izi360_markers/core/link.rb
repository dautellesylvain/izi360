# IZI360 Markers — core/link.rb
# Gestion des liens entre markers (graphe de navigation)

module IZI360
  module Markers
    module Link

      LINK_LAYER = 'IZI360_Links'

      # ── Créer un lien entre deux markers ────────────────────
      def self.create(model, from_instance, to_instance, bidirectional: true)
        from_id = Marker.get_attr(from_instance, 'marker_id')
        to_id   = Marker.get_attr(to_instance,   'marker_id')
        return if from_id.nil? || to_id.nil?
        return if from_id == to_id

        # Ajouter to_id dans les links de from
        add_link(from_instance, to_id)

        # Si aller-retour, ajouter from_id dans les links de to
        add_link(to_instance, from_id) if bidirectional

        # Dessiner la ligne visuelle entre les deux markers
        draw_link_line(model, from_instance, to_instance)

        true
      end

      # ── Ajouter un ID dans la liste des liens d'un marker ───
      def self.add_link(instance, target_id)
        raw   = Marker.get_attr(instance, 'links') || '[]'
        links = JSON.parse(raw) rescue []
        return if links.include?(target_id)
        links << target_id
        Marker.set_attr(instance, 'links', links.to_json)
      end

      # ── Supprimer un lien entre deux markers ────────────────
      def self.remove_link(from_instance, to_id)
        raw   = Marker.get_attr(from_instance, 'links') || '[]'
        links = JSON.parse(raw) rescue []
        links.delete(to_id)
        Marker.set_attr(from_instance, 'links', links.to_json)
      end

      # ── Récupérer les liens d'un marker ─────────────────────
      def self.get_links(instance)
        raw = Marker.get_attr(instance, 'links') || '[]'
        JSON.parse(raw) rescue []
      end

      # ── Supprimer tous les liens du marker sélectionné ──────
      def self.delete_links_from_selected
        model    = Sketchup.active_model
        selected = model.selection.first
        unless Marker.marker?(selected)
          UI.messagebox('Veuillez sélectionner un marker IZI360.')
          return
        end
        marker_id = Marker.get_attr(selected, 'marker_id')
        # Retirer ce marker des liens de tous les autres
        Marker.all(model).each do |m|
          remove_link(m, marker_id)
        end
        # Vider les liens du marker sélectionné
        Marker.set_attr(selected, 'links', '[]')
        # Rafraîchir les lignes visuelles
        refresh_link_lines(model)
        UI.messagebox("Liens supprimés pour : #{Marker.get_attr(selected, 'name')}")
      end

      # ── Sérialiser tous les liens pour l'export ─────────────
      def self.all_links(model)
        links = []
        Marker.all(model).each do |instance|
          from_id   = Marker.get_attr(instance, 'marker_id')
          targets   = get_links(instance)
          targets.each do |to_id|
            links << { 'from' => from_id, 'to' => to_id }
          end
        end
        links
      end

      # ── Dessiner une ligne visuelle entre deux markers ───────
      def self.draw_link_line(model, from_inst, to_inst)
        ensure_link_layer(model)
        from_pos = from_inst.transformation.origin
        to_pos   = to_inst.transformation.origin

        # Élever légèrement pour la visibilité
        from_pt  = Geom::Point3d.new(from_pos.x, from_pos.y, from_pos.z + 1500.mm)
        to_pt    = Geom::Point3d.new(to_pos.x,   to_pos.y,   to_pos.z   + 1500.mm)

        model.start_operation('IZI360 Link Line', true)
        edge = model.active_entities.add_line(from_pt, to_pt)
        if edge
          edge.layer = model.layers[LINK_LAYER]
          edge.color = Sketchup::Color.new(152, 0, 255)
          edge.width = 2 rescue nil
          from_id = Marker.get_attr(from_inst, 'marker_id')
          to_id   = Marker.get_attr(to_inst,   'marker_id')
          edge.set_attribute('IZI360_link', 'from', from_id)
          edge.set_attribute('IZI360_link', 'to',   to_id)
        end
        model.commit_operation
      end

      # ── Rafraîchir toutes les lignes visuelles ───────────────
      def self.refresh_link_lines(model)
        # Supprimer les anciennes lignes IZI360
        to_erase = model.active_entities.select do |e|
          e.is_a?(Sketchup::Edge) && !e.get_attribute('IZI360_link', 'from').nil?
        end
        model.active_entities.erase_entities(to_erase) unless to_erase.empty?

        # Redessiner depuis les attributs
        Marker.all(model).each do |from_inst|
          from_id = Marker.get_attr(from_inst, 'marker_id')
          get_links(from_inst).each do |to_id|
            to_inst = Marker.find_by_id(model, to_id)
            draw_link_line(model, from_inst, to_inst) if to_inst
          end
        end
      end

      private

      def self.ensure_link_layer(model)
        model.layers.add(LINK_LAYER) unless model.layers[LINK_LAYER]
      end

    end
  end
end
