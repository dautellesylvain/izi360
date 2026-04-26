# IZI360 Markers — ui/panel.rb
# Panneau HTML de propriétés du marker sélectionné

module IZI360
  module Markers
    module Panel

      def self.show_properties
        model    = Sketchup.active_model
        selected = model.selection.first

        unless Marker.marker?(selected)
          UI.messagebox('Sélectionnez un marker IZI360 pour voir ses propriétés.')
          return
        end

        marker_data = {
          name:          Marker.get_attr(selected, 'name') || selected.name,
          camera_height: Marker.get_attr(selected, 'camera_height') || Marker::CAMERA_HEIGHT_DEFAULT,
          export:        Marker.get_attr(selected, 'export') != false,
          preset:        Marker.get_attr(selected, 'preset') || 'default',
          marker_id:     Marker.get_attr(selected, 'marker_id'),
          links:         Link.get_links(selected),
        }

        dialog = UI::HtmlDialog.new(
          dialog_title: "IZI360 — #{marker_data[:name]}",
          scrollable:   false,
          resizable:    false,
          width:        380,
          height:       420,
          left:         200,
          top:          150,
          style:        UI::HtmlDialog::STYLE_DIALOG
        )

        links_count = marker_data[:links].size
        links_html  = links_count > 0 ?
          "<div class='links'>🔗 #{links_count} lien(s) de navigation</div>" :
          "<div class='links empty'>Aucun lien — utilisez l'outil Relier</div>"

        html = <<~HTML
          <!DOCTYPE html><html><head><meta charset="UTF-8">
          <style>
            *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
            body{background:#1a1a2e;color:#f0f2f7;padding:20px;display:flex;flex-direction:column;gap:16px}
            h2{font-size:15px;font-weight:700;color:#fff;border-bottom:1px solid #2d2d4e;padding-bottom:12px}
            label{display:block;font-size:11px;color:#9ca3af;margin-bottom:5px;font-weight:600;text-transform:uppercase;letter-spacing:.05em}
            input[type=text],input[type=number],select{width:100%;padding:9px 12px;border-radius:8px;border:1px solid #2d2d4e;background:#0f1117;color:#fff;font-size:14px;outline:none}
            input:focus,select:focus{border-color:#1d4ed8}
            .row{display:flex;gap:12px}
            .row>div{flex:1}
            .check-row{display:flex;align-items:center;gap:10px;padding:10px 0}
            .check-row input{width:auto}
            .check-row label{margin:0;text-transform:none;font-size:13px;color:#e0e0e0}
            .links{font-size:12px;padding:8px 12px;border-radius:8px;background:#0f1117;border:1px solid #2d2d4e;color:#60a5fa}
            .links.empty{color:#4b5563}
            .id{font-size:10px;color:#374151;margin-top:4px}
            .btns{display:flex;gap:10px;margin-top:4px}
            .btn{flex:1;padding:10px;border-radius:8px;border:none;font-size:13px;font-weight:700;cursor:pointer}
            .cancel{background:#2d2d4e;color:#9ca3af}.cancel:hover{background:#3d3d5e}
            .save{background:#1d4ed8;color:#fff}.save:hover{background:#1e40af}
          </style></head><body>
          <h2>📍 Propriétés du marker</h2>
          <div>
            <label>Nom</label>
            <input type="text" id="name" value="#{marker_data[:name]}">
          </div>
          <div class="row">
            <div>
              <label>Hauteur caméra (mm)</label>
              <input type="number" id="height" value="#{marker_data[:camera_height]}" min="500" max="3000" step="50">
            </div>
            <div>
              <label>Preset visuel</label>
              <select id="preset">
                <option value="default"    #{marker_data[:preset]=='default'    ? 'selected' : ''}>Par défaut</option>
                <option value="white_model"#{marker_data[:preset]=='white_model'? 'selected' : ''}>Modèle blanc</option>
                <option value="soft_shadow"#{marker_data[:preset]=='soft_shadow'? 'selected' : ''}>Ombres douces</option>
                <option value="concept"    #{marker_data[:preset]=='concept'    ? 'selected' : ''}>Esquisse</option>
              </select>
            </div>
          </div>
          <div class="check-row">
            <input type="checkbox" id="export" #{marker_data[:export] ? 'checked' : ''}>
            <label for="export">Inclure dans l'export</label>
          </div>
          #{links_html}
          <div class="id">ID : #{marker_data[:marker_id]}</div>
          <div class="btns">
            <button class="btn cancel" onclick="sketchup.cancel()">Annuler</button>
            <button class="btn save"   onclick="save()">✓ Enregistrer</button>
          </div>
          <script>
            function save() {
              sketchup.save(
                document.getElementById('name').value.trim(),
                parseInt(document.getElementById('height').value),
                document.getElementById('export').checked,
                document.getElementById('preset').value
              )
            }
          </script></body></html>
        HTML

        dialog.set_html(html)
        dialog.add_action_callback('cancel') { |_| dialog.close }
        dialog.add_action_callback('save') { |_, name, height, export_flag, preset|
          model.start_operation('IZI360 Propriétés marker', true)
          Marker.set_attr(selected, 'name',          name)
          Marker.set_attr(selected, 'camera_height', height.to_i)
          Marker.set_attr(selected, 'export',        export_flag)
          Marker.set_attr(selected, 'preset',        preset)
          selected.name = name
          model.commit_operation
          dialog.close
          UI.messagebox("✓ Marker \"#{name}\" mis à jour !")
        }
        dialog.show_modal
      end

    end
  end
end
