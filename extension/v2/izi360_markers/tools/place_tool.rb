# IZI360 Markers — tools/place_tool.rb
# Outil interactif de placement de markers dans le modèle

module IZI360
  module Markers

    class PlaceTool

      def initialize
        @ip = Sketchup::InputPoint.new
        @cursor_id = nil
      end

      def activate
        @ip = Sketchup::InputPoint.new
        update_status
      end

      def deactivate(view)
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        @ip.pick(view, x, y)
        view.tooltip = @ip.tooltip
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        @ip.pick(view, x, y)
        position = @ip.position

        # Placer le marker au sol (z = 0 sauf si on clique sur une face)
        pos = Geom::Point3d.new(position.x, position.y, position.z)

        model = Sketchup.active_model
        model.start_operation('Placer marker IZI360', true)
        instance = Marker.place(model, pos)
        model.commit_operation

        # Sélectionner le marker placé
        model.selection.clear
        model.selection.add(instance)

        UI.messagebox(
          "✓ Marker \"#{Marker.get_attr(instance, 'name')}\" placé !\n\n" +
          "• Tournez-le pour définir la direction 0° du panorama\n" +
          "• Utilisez 'Propriétés' pour le renommer\n" +
          "• Utilisez 'Relier' pour créer des liens de navigation",
          MB_OK
        )

        # Rester en mode placement pour poser plusieurs markers
        update_status
      end

      def onKeyDown(key, repeat, flags, view)
        # Echap = quitter l'outil
        if key == 27
          Sketchup.active_model.tools.pop_tool
          return true
        end
        false
      end

      def draw(view)
        return unless @ip.valid?
        @ip.draw(view)
        # Prévisualisation : cercle au sol
        pos    = @ip.position
        pts    = []
        16.times do |i|
          angle = i * 2 * Math::PI / 16
          pts << Geom::Point3d.new(
            pos.x + 150.mm * Math.cos(angle),
            pos.y + 150.mm * Math.sin(angle),
            pos.z
          )
        end
        pts << pts.first
        view.drawing_color = 'blue'
        view.line_width    = 2
        view.draw(GL_LINE_STRIP, pts)
      end

      def getMenu(menu)
        menu.add_item('Quitter le mode placement') {
          Sketchup.active_model.tools.pop_tool
        }
      end

      private

      def update_status
        Sketchup.status_text = '📍 IZI360 — Cliquez pour placer un marker | Echap pour quitter'
      end

    end

  end
end
