# IZI360 Markers — tools/link_tool.rb
# Outil interactif pour relier deux markers

module IZI360
  module Markers

    class LinkTool

      def initialize
        @first_marker  = nil
        @hover_marker  = nil
      end

      def activate
        @first_marker = nil
        update_status
      end

      def deactivate(view)
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        # Détecter si on survole un marker
        ph = view.pick_helper
        ph.do_pick(x, y)
        entity = ph.best_picked
        @hover_marker = Marker.marker?(entity) ? entity : nil
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        ph = view.pick_helper
        ph.do_pick(x, y)
        entity = ph.best_picked

        unless Marker.marker?(entity)
          UI.messagebox('Cliquez sur un marker IZI360 (l\'objet avec la flèche).')
          return
        end

        if @first_marker.nil?
          # Premier clic — sélectionner le marker de départ
          @first_marker = entity
          name = Marker.get_attr(entity, 'name')
          Sketchup.status_text = "🔗 IZI360 — Départ : #{name} | Cliquez sur le marker d'arrivée | Echap pour annuler"
          view.invalidate
        else
          # Deuxième clic — créer le lien
          if entity == @first_marker
            UI.messagebox('Vous ne pouvez pas relier un marker à lui-même.')
            return
          end

          from_name = Marker.get_attr(@first_marker, 'name')
          to_name   = Marker.get_attr(entity, 'name')

          # Demander si aller-retour
          choice = UI.messagebox(
            "Créer un lien entre :\n• #{from_name}\n• #{to_name}\n\nVoulez-vous un lien aller-retour ?",
            MB_YESNOCANCEL
          )

          if choice == IDCANCEL
            @first_marker = nil
            update_status
            return
          end

          bidirectional = (choice == IDYES)

          model = Sketchup.active_model
          model.start_operation('IZI360 Lien', true)
          result = Link.create(model, @first_marker, entity, bidirectional: bidirectional)
          model.commit_operation

          if result
            direction = bidirectional ? 'aller-retour' : 'aller simple'
            UI.messagebox("✓ Lien #{direction} créé :\n#{from_name} → #{to_name}")
          end

          @first_marker = nil
          update_status
          view.invalidate
        end
      end

      def onKeyDown(key, repeat, flags, view)
        if key == 27
          if @first_marker
            @first_marker = nil
            update_status
          else
            Sketchup.active_model.tools.pop_tool
          end
          return true
        end
        false
      end

      def draw(view)
        # Surligner le marker sélectionné en premier
        if @first_marker
          bb = @first_marker.bounds
          view.drawing_color = 'green'
          view.line_width    = 3
          draw_bounds_box(view, bb)
        end
        # Surligner le marker survolé
        if @hover_marker && @hover_marker != @first_marker
          bb = @hover_marker.bounds
          view.drawing_color = 'cyan'
          view.line_width    = 2
          draw_bounds_box(view, bb)
        end
      end

      def getMenu(menu)
        menu.add_item('Annuler') {
          @first_marker = nil
          update_status
        }
        menu.add_item('Quitter le mode liaison') {
          Sketchup.active_model.tools.pop_tool
        }
      end

      private

      def update_status
        Sketchup.status_text = '🔗 IZI360 — Cliquez sur le marker de départ | Echap pour quitter'
      end

      def draw_bounds_box(view, bb)
        pts = [
          bb.corner(0), bb.corner(1), bb.corner(3), bb.corner(2), bb.corner(0),
          bb.corner(4), bb.corner(5), bb.corner(7), bb.corner(6), bb.corner(4),
        ]
        view.draw(GL_LINE_STRIP, pts)
        [[0,4],[1,5],[2,6],[3,7]].each do |a,b|
          view.draw(GL_LINES, [bb.corner(a), bb.corner(b)])
        end
      end

    end

  end
end
