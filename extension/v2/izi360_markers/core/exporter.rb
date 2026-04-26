# IZI360 Markers — core/exporter.rb
# Export des markers + panoramas vers le backend IZI360

module IZI360
  module Markers
    module Exporter

      FACE_SIZE = 2048

      def self.run
        model   = Sketchup.active_model
        markers = Marker.all(model).select { |m| Marker.get_attr(m, 'export') != false }

        if markers.empty?
          UI.messagebox("Aucun marker à exporter.\n\nPlacez des markers avec l'outil 📍 Placer un marker.")
          return
        end

        # Vérifier la clé d'activation
        key = IZI360::Markers.activation_key
        unless key
          UI.messagebox("Clé d'activation manquante.\nUtilisez Extensions > IZI360 Markers > 🔑 Saisir ma clé.")
          return
        end

        # Nom du projet
        model_name = File.basename(model.path || 'Mon projet', '.*')
        results    = UI.inputbox(['Nom du projet'], [model_name], 'IZI360 — Export')
        return unless results
        project_name = results[0].strip
        return if project_name.empty?

        # Récupérer les scènes existantes du projet
        existing_scenes = fetch_existing_scenes(key, project_name)

        # Toutes les scènes du modèle pour le dropdown floorplan
        all_scenes = model.pages.map(&:name)

        # Fenêtre de sélection avec statut
        result = show_selection_dialog(markers, project_name, existing_scenes, all_scenes)
        return unless result

        selected_markers = markers.select { |m|
          result[:selected].include?(Marker.get_attr(m, 'marker_id'))
        }
        floorplan_scene = result[:floorplan_scene]
        return if selected_markers.empty?

        # Sauvegarder la caméra et l'état actuel
        original_camera = model.active_view.camera.clone
        original_page   = model.pages.selected_page

        # Masquer les markers, étiquettes et lignes de liens pendant l'export
        markers_hidden    = []
        link_lines_hidden = []
        model.active_entities.each do |e|
          if Marker.marker?(e)
            if e.visible?
              e.visible = false
              markers_hidden << e
            end
          elsif e.is_a?(Sketchup::Edge) && !e.get_attribute('IZI360_link', 'from').nil?
            if e.visible?
              e.visible = false
              link_lines_hidden << e
            end
          end
        end
        Marker.hide_labels(model)
        link_layer = model.layers[Link::LINK_LAYER]
        link_layer_was_visible = link_layer ? link_layer.visible? : true
        link_layer.visible = false if link_layer
        model.active_view.refresh

        tmp_dir  = Dir.mktmpdir('izi360_markers_')
        errors   = []
        success  = []
        # Inclure TOUS les markers du modèle dans les données
        # pour que le backend puisse calculer les hotspots entre toutes les scènes
        all_data = {
          'project_name' => project_name,
          'markers'      => Marker.all(model).map { |m| Marker.to_hash(m) },
          'links'        => Link.all_links(model),
        }

        selected_markers.each do |marker_inst|
          marker_hash = Marker.to_hash(marker_inst)
          name        = marker_hash['name']

          begin
            # Positionner la caméra au marker
            position_camera(model, marker_inst, marker_hash)
            model.active_view.refresh
            sleep(0.05) rescue nil

            # Appliquer le preset visuel
            apply_preset(model, marker_hash['preset'])
            model.active_view.refresh

            # Activer UseSunForAllShading
            begin
              si = model.shadow_info
              si['UseSunForAllShading'] = true if si
            rescue; end
            model.active_view.refresh

            # Capturer le cubemap
            face_paths = capture_cubemap(model, marker_inst, marker_hash, tmp_dir)

            unless face_paths
              errors << "#{name} : capture échouée"
              next
            end

            # Upload vers backend
            res = upload_marker(face_paths, key, project_name, marker_hash)

            if res && res['status'] == 'success'
              success << name
            else
              errors << "#{name} : #{res&.dig('error') || 'Erreur upload'}"
            end

          rescue => e
            errors << "#{name} : #{e.message} (#{e.backtrace.first})"
          ensure
            face_paths&.values&.each { |p| File.delete(p) rescue nil }
            restore_preset(model)
          end
        end

        # Restaurer la caméra originale
        begin
          model.active_view.camera = original_camera
        rescue; end
        begin
          model.pages.selected_page = original_page if original_page
        rescue; end

        # Réafficher les markers, étiquettes et lignes de liens
        markers_hidden.each    { |e| e.visible = true rescue nil }
        link_lines_hidden.each { |e| e.visible = true rescue nil }
        Marker.show_labels(model)
        link_layer.visible = link_layer_was_visible if link_layer rescue nil
        model.active_view.refresh

        # Envoyer tous les markers + liens au backend pour calcul des hotspots
        if success.count > 1 && all_data['links'].any?
          hotspot_res = send_hotspot_request(key, all_data)
          if hotspot_res && hotspot_res['status'] == 'success'
            hotspots_count = hotspot_res['hotspots_created'] || 0
          end
        end

        # Exporter le plan si une scène FLOORPLAN existe
        floorplan_exported = false
        if floorplan_scene && !floorplan_scene.empty?
          fp_res = export_floorplan(model, selected_markers, tmp_dir, key, project_name, floorplan_scene)
          floorplan_exported = fp_res && fp_res['status'] == 'success'
        end

        # Fenêtre de résultat
        show_result_dialog(success, errors, all_data, hotspots_count || 0, floorplan_exported)

      rescue => e
        UI.messagebox("Erreur inattendue : #{e.message}\n\nFichier : #{e.backtrace.first}")
      ensure
        FileUtils.remove_entry(tmp_dir) rescue nil if defined?(tmp_dir)
      end

      private

      # ── Positionner la caméra au marker ──────────────────────
      def self.position_camera(model, marker_inst, marker_hash)
        view    = model.active_view
        t       = marker_inst.transformation
        origin  = t.origin
        height  = marker_hash['camera_height'].to_f.mm

        eye = Geom::Point3d.new(origin.x, origin.y, origin.z + height)

        # Direction de référence = axe Y du marker (flèche)
        y_axis  = t.yaxis
        target  = eye.offset(y_axis, 1000.mm)

        cam = Sketchup::Camera.new(eye, target, Geom::Vector3d.new(0, 0, 1))
        cam.fov         = 90
        cam.perspective = true
        view.camera = cam
      end

      # ── Capturer les 6 faces cubemap ─────────────────────────
      def self.capture_cubemap(model, marker_inst, marker_hash, tmp_dir)
        view   = model.active_view
        cam    = view.camera
        origin = cam.eye

        # Utiliser les axes locaux du marker
        # front = direction de la flèche (yaxis du marker) = 0° du panorama
        t      = marker_inst.transformation
        f      = t.yaxis   # front = direction flèche
        r      = t.xaxis   # right
        bk     = Geom::Vector3d.new(-f.x, -f.y, -f.z)  # back
        l      = Geom::Vector3d.new(-r.x, -r.y, -r.z)  # left
        up     = Geom::Vector3d.new(0, 0, 1)
        down   = Geom::Vector3d.new(0, 0, -1)

        directions = {
          'front'  => [f,    up],
          'back'   => [bk,   up],
          'right'  => [r,    up],
          'left'   => [l,    up],
          'top'    => [up,   Geom::Vector3d.new(f.x,  f.y,  f.z)],
          'bottom' => [down, Geom::Vector3d.new(-f.x, -f.y, -f.z)],
        }

        face_paths = {}
        safe_name  = marker_hash['marker_id']

        directions.each do |face_name, (target_dir, up_dir)|
          target  = origin.offset(target_dir, 100)
          new_cam = Sketchup::Camera.new(origin, target, up_dir)
          new_cam.fov         = 90
          new_cam.perspective = true
          view.camera = new_cam
          view.refresh

          path = File.join(tmp_dir, "#{safe_name}_#{face_name}.jpg")
          view.write_image({
            filename:    path,
            width:       FACE_SIZE,
            height:      FACE_SIZE,
            antialias:   true,
            compression: 0.9,
            transparent: false
          })
          face_paths[face_name] = path
        end

        view.camera = cam
        view.refresh
        face_paths
      end

      # ── Uploader un marker vers le backend ───────────────────
      def self.upload_marker(face_paths, activation_key, project_name, marker_hash)
        uri  = URI("#{BACKEND_URL}/api/stitch-marker")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.read_timeout = 300
        http.open_timeout = 30

        boundary   = "IZI360M#{Time.now.to_i}"
        body_parts = []

        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"project_name\"\r\n\r\n#{project_name}"
        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"marker_data\"\r\n\r\n#{marker_hash.to_json}"

        ['front', 'back', 'left', 'right', 'top', 'bottom'].each do |face|
          path = face_paths[face]
          next unless path && File.exist?(path)
          data = File.binread(path)
          body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{face}\"; filename=\"#{face}.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n#{data}"
        end
        body_parts << "--#{boundary}--"

        body = body_parts.map { |p| p.force_encoding('BINARY') }.join("\r\n".force_encoding('BINARY'))

        req = Net::HTTP::Post.new(uri.path)
        req['Authorization']  = "Bearer #{activation_key}"
        req['Content-Type']   = "multipart/form-data; boundary=#{boundary}"
        req['Content-Length'] = body.bytesize.to_s
        req.body = body

        JSON.parse(http.request(req).body)
      rescue => e
        { 'status' => 'error', 'error' => e.message }
      end

      # ── Presets visuels ───────────────────────────────────────
      def self.apply_preset(model, preset)
        # Presets désactivés en V1 — trop instables selon les versions SketchUp
      end

      def self.restore_preset(model)
        # Rien à restaurer
      end

      # ── Récupérer les scènes existantes du projet ────────────
      def self.fetch_existing_scenes(activation_key, project_name)
        uri  = URI("#{BACKEND_URL}/api/project-scenes?project_name=#{URI.encode_www_form_component(project_name)}")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.read_timeout = 10
        req = Net::HTTP::Get.new(uri.request_uri)
        req['Authorization'] = "Bearer #{activation_key}"
        res = JSON.parse(http.request(req).body)
        res['scene_names'] || []
      rescue
        []
      end

      # ── Fenêtre de sélection avec statut ─────────────────────
      def self.show_selection_dialog(markers, project_name, existing_scenes, all_scenes)
        result = nil

        markers_data = markers.map.with_index(1) do |m, i|
          name      = Marker.get_attr(m, 'name') || "Marker #{i}"
          mid       = Marker.get_attr(m, 'marker_id')
          num       = Marker.get_attr(m, 'number') || i
          is_update = existing_scenes.include?(name)
          { id: mid, name: name, num: num, is_update: is_update }
        end

        markers_json = markers_data.to_json
        scenes_json  = all_scenes.to_json

        dialog = UI::HtmlDialog.new(
          dialog_title: 'IZI360 Markers — Export',
          scrollable:   false,
          resizable:    true,
          width:        500,
          height:       640,
          left:         200,
          top:          100,
          style:        UI::HtmlDialog::STYLE_DIALOG
        )

        html = <<~HTML
          <!DOCTYPE html><html><head><meta charset="UTF-8">
          <style>
            *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
            body{background:#1a1a2e;color:#f0f2f7;padding:20px;display:flex;flex-direction:column;height:100vh;gap:14px}
            h2{font-size:15px;font-weight:700;color:#fff}
            .project{font-size:12px;color:#6b7280}
            .actions{display:flex;gap:8px;flex-wrap:wrap}
            .act-btn{font-size:11px;color:#1d4ed8;cursor:pointer;background:none;border:none;padding:0;text-decoration:underline}
            .fp-section{display:flex;flex-direction:column;gap:6px;padding:10px 12px;border-radius:8px;background:#0f1117;border:1px solid #2d2d4e}
            .fp-label{font-size:11px;color:#9ca3af;font-weight:600;text-transform:uppercase;letter-spacing:.05em}
            select{width:100%;padding:8px 12px;border-radius:8px;border:1px solid #2d2d4e;background:#1a1a2e;color:#fff;font-size:13px;outline:none}
            select:focus{border-color:#1d4ed8}
            .list{display:flex;flex-direction:column;gap:8px;overflow-y:auto;flex:1}
            .item{display:flex;align-items:center;gap:12px;padding:10px 14px;border-radius:8px;border:2px solid #2d2d4e;background:#0f1117;cursor:pointer;transition:all .15s;user-select:none}
            .item.sel{border-color:#1d4ed8;background:rgba(29,78,216,.1)}
            .item:hover{border-color:#3b5fc0}
            .chk{width:20px;height:20px;border-radius:5px;border:2px solid #4b5563;background:transparent;display:flex;align-items:center;justify-content:center;flex-shrink:0;font-size:13px;font-weight:700}
            .item.sel .chk{background:#1d4ed8;border-color:#1d4ed8}
            .num{font-size:18px;font-weight:900;color:#aec6ff;width:28px;text-align:center;flex-shrink:0}
            .info{display:flex;flex-direction:column;flex:1;gap:2px}
            .name{font-size:14px;font-weight:600}
            .badge{font-size:10px;font-weight:700;padding:2px 7px;border-radius:20px}
            .new{background:rgba(34,197,94,.15);color:#22c55e}
            .update{background:rgba(245,158,11,.15);color:#f59e0b}
            .btns{display:flex;gap:10px;flex-shrink:0}
            .btn{flex:1;padding:11px;border-radius:8px;border:none;font-size:13px;font-weight:700;cursor:pointer}
            .cancel{background:#2d2d4e;color:#9ca3af}.cancel:hover{background:#3d3d5e}
            .export{background:#1d4ed8;color:#fff}.export:hover{background:#1e40af}
          </style></head><body>
          <h2>Exporter vers IZI360</h2>
          <div class="project">Projet : #{project_name}</div>

          <div class="fp-section">
            <div class="fp-label">🗺 Plan de l'espace (optionnel)</div>
            <select id="floorplan-scene">
              <option value="">— Aucun plan —</option>
            </select>
          </div>

          <div class="actions">
            <button class="act-btn" onclick="selectAll()">Tout sélectionner</button>
            <span style="color:#374151">·</span>
            <button class="act-btn" onclick="selectNone()">Tout désélectionner</button>
            <span style="color:#374151">·</span>
            <button class="act-btn" onclick="selectNew()">Nouveaux uniquement</button>
            <span style="color:#374151">·</span>
            <button class="act-btn" onclick="selectUpdates()">Mises à jour uniquement</button>
          </div>
          <div class="list" id="list"></div>
          <div class="btns">
            <button class="btn cancel" onclick="sketchup.cancel()">Annuler</button>
            <button class="btn export" onclick="go()">▶ Exporter</button>
          </div>
          <script>
            const markers = #{markers_json};
            const scenes  = #{scenes_json};
            const sel  = new Set(markers.map(m => m.id));
            const list = document.getElementById('list');
            const fpSel = document.getElementById('floorplan-scene');

            // Peupler la liste des scènes
            scenes.forEach(s => {
              const opt = document.createElement('option');
              opt.value = s; opt.textContent = s;
              fpSel.appendChild(opt);
            });

            markers.forEach(m => {
              const d = document.createElement('div');
              d.className = 'item sel';
              d.dataset.id = m.id;
              d.innerHTML = \`
                <div class="chk">✓</div>
                <div class="num">\${m.num}</div>
                <div class="info">
                  <span class="name">\${m.name}</span>
                  <span class="badge \${m.is_update ? 'update' : 'new'}">\${m.is_update ? '🔄 Mise à jour' : '🆕 Nouveau'}</span>
                </div>
              \`;
              d.onclick = () => {
                if (sel.has(m.id)) { sel.delete(m.id); d.classList.remove('sel'); d.querySelector('.chk').textContent=''; }
                else { sel.add(m.id); d.classList.add('sel'); d.querySelector('.chk').textContent='✓'; }
              };
              list.appendChild(d);
            });

            function selectAll()     { markers.forEach(m => { sel.add(m.id);    document.querySelector(\`[data-id="\${m.id}"]\`).classList.add('sel');    document.querySelector(\`[data-id="\${m.id}"] .chk\`).textContent='✓'; }); }
            function selectNone()    { markers.forEach(m => { sel.delete(m.id); document.querySelector(\`[data-id="\${m.id}"]\`).classList.remove('sel'); document.querySelector(\`[data-id="\${m.id}"] .chk\`).textContent='';  }); }
            function selectNew()     { selectNone(); markers.filter(m=>!m.is_update).forEach(m=>{ sel.add(m.id); document.querySelector(\`[data-id="\${m.id}"]\`).classList.add('sel'); document.querySelector(\`[data-id="\${m.id}"] .chk\`).textContent='✓'; }); }
            function selectUpdates() { selectNone(); markers.filter(m=>m.is_update).forEach(m=>{ sel.add(m.id); document.querySelector(\`[data-id="\${m.id}"]\`).classList.add('sel'); document.querySelector(\`[data-id="\${m.id}"] .chk\`).textContent='✓'; }); }

            function go() {
              if (sel.size === 0) { alert('Sélectionnez au moins un marker.'); return; }
              sketchup.export_selected(JSON.stringify(Array.from(sel)), fpSel.value);
            }
          </script></body></html>
        HTML

        dialog.set_html(html)
        dialog.add_action_callback('cancel') { |_| result = nil; dialog.close }
        dialog.add_action_callback('export_selected') { |_, ids_json, floorplan_scene|
          result = {
            selected:        JSON.parse(ids_json),
            floorplan_scene: floorplan_scene.to_s.strip,
          }
          dialog.close
        }
        dialog.show_modal
        result
      end

      # ── Actualiser le plan uniquement ────────────────────────
      def self.refresh_floorplan
        model = Sketchup.active_model
        key   = IZI360::Markers.activation_key
        unless key
          UI.messagebox("Clé d'activation manquante.")
          return
        end

        markers = Marker.all(model)
        if markers.empty?
          UI.messagebox("Aucun marker trouvé dans le modèle.")
          return
        end

        all_scenes = model.pages.map(&:name)
        if all_scenes.empty?
          UI.messagebox("Aucune scène trouvée dans le modèle.")
          return
        end

        # Nom du projet
        model_name = File.basename(model.path || 'Mon projet', '.*')
        results    = UI.inputbox(['Nom du projet'], [model_name], 'IZI360 — Actualiser le plan')
        return unless results
        project_name = results[0].strip
        return if project_name.empty?

        # Fenêtre de sélection de la scène floorplan
        selected_scene = nil
        dialog = UI::HtmlDialog.new(
          dialog_title: 'IZI360 — Choisir la scène plan',
          scrollable: false, resizable: false,
          width: 380, height: 220, left: 200, top: 200,
          style: UI::HtmlDialog::STYLE_DIALOG
        )

        scenes_options = all_scenes.map { |s| "<option value=\"#{s.gsub('"','&quot;')}\">#{s}</option>" }.join
        dialog.set_html(<<~HTML)
          <!DOCTYPE html><html><head><meta charset="UTF-8">
          <style>
            *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
            body{background:#1a1a2e;color:#f0f2f7;padding:24px;display:flex;flex-direction:column;gap:16px;height:100vh;justify-content:center}
            h2{font-size:14px;font-weight:700;color:#fff}
            label{font-size:12px;color:#9ca3af}
            select{width:100%;padding:9px 12px;border-radius:8px;border:1px solid #2d2d4e;background:#0f1117;color:#fff;font-size:14px;outline:none;margin-top:6px}
            .btns{display:flex;gap:10px}
            .btn{flex:1;padding:10px;border-radius:8px;border:none;font-size:13px;font-weight:700;cursor:pointer}
            .cancel{background:#2d2d4e;color:#9ca3af}
            .ok{background:#1d4ed8;color:#fff}
          </style></head><body>
          <h2>🗺 Choisir la scène à utiliser comme plan</h2>
          <div>
            <label>Scène SketchUp</label>
            <select id="scene">#{scenes_options}</select>
          </div>
          <div class="btns">
            <button class="btn cancel" onclick="sketchup.cancel()">Annuler</button>
            <button class="btn ok" onclick="sketchup.select(document.getElementById('scene').value)">✓ Actualiser</button>
          </div>
          </body></html>
        HTML

        dialog.add_action_callback('cancel') { |_| selected_scene = nil; dialog.close }
        dialog.add_action_callback('select') { |_, scene| selected_scene = scene; dialog.close }
        dialog.show_modal

        return unless selected_scene && !selected_scene.empty?

        # Exporter uniquement le plan
        tmp_dir = Dir.mktmpdir('izi360_fp_')
        begin
          fp_res = export_floorplan(model, markers, tmp_dir, key, project_name, selected_scene)
          if fp_res && fp_res['status'] == 'success'
            count  = fp_res['hotspots_count'] || 0
            dialog2 = UI::HtmlDialog.new(
              dialog_title: 'IZI360 — Plan actualisé',
              scrollable: false, resizable: false,
              width: 380, height: 200, left: 200, top: 200,
              style: UI::HtmlDialog::STYLE_DIALOG
            )
            dialog2.set_html(<<~HTML)
              <!DOCTYPE html><html><head><meta charset="UTF-8">
              <style>*{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
              body{background:#1a1a2e;color:#f0f2f7;padding:28px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;height:100vh;text-align:center}
              .icon{font-size:36px} h2{font-size:17px;font-weight:700;color:#22c55e}
              .sub{font-size:13px;color:#9ca3af}
              .btn{background:#1d4ed8;color:#fff;border:none;border-radius:10px;padding:12px 28px;font-size:14px;font-weight:700;cursor:pointer}
              .btn:hover{background:#1e40af}</style></head><body>
              <div class="icon">🗺</div>
              <h2>Plan actualisé !</h2>
              <div class="sub">#{count} point(s) de navigation sur le plan</div>
              <button class="btn" onclick="sketchup.open_app()">▶ Ouvrir IZI360</button>
              </body></html>
            HTML
            dialog2.add_action_callback('open_app') { |_| UI.openURL(IZI360_ACCOUNT_URL); dialog2.close }
            dialog2.show
          else
            UI.messagebox("Erreur : #{fp_res&.dig('error') || 'Inconnue'}")
          end
        rescue => e
          UI.messagebox("Erreur : #{e.message}")
        ensure
          FileUtils.remove_entry(tmp_dir) rescue nil
        end
      end

      # ── Export du plan ────────────────────────────────────────
      def self.export_floorplan(model, markers, tmp_dir, activation_key, project_name, scene_name)
        page = model.pages.find { |p| p.name == scene_name }
        return { 'status' => 'error', 'error' => 'Scène non trouvée' } unless page

        view = model.active_view
        original_camera = view.camera.clone
        original_page   = model.pages.selected_page

        model.pages.selected_page = page
        view.refresh
        sleep(0.1) rescue nil

        # Activer projection parallèle
        # Masquer markers, étiquettes et liens pendant l'export du plan
        markers_hidden    = []
        link_lines_hidden = []
        model.active_entities.each do |e|
          if Marker.marker?(e) || (e.is_a?(Sketchup::Text) && !e.get_attribute('IZI360_label', 'marker_id').nil?)
            if e.visible?
              e.visible = false
              markers_hidden << e
            end
          elsif e.is_a?(Sketchup::Edge) && !e.get_attribute('IZI360_link', 'from').nil?
            if e.visible?
              e.visible = false
              link_lines_hidden << e
            end
          end
        end
        link_layer = model.layers[Link::LINK_LAYER]
        link_layer_was_visible = link_layer ? link_layer.visible? : true
        link_layer.visible = false if link_layer
        model.active_view.refresh
        sleep(0.05) rescue nil

        # Capturer les positions normalisées des markers
        vw = view.vpwidth.to_f
        vh = view.vpheight.to_f
        marker_positions = []

        markers.each do |marker_inst|
          mid  = Marker.get_attr(marker_inst, 'marker_id')
          name = Marker.get_attr(marker_inst, 'name')
          pos  = marker_inst.transformation.origin
          begin
            screen_pt = view.screen_coords(pos)
            x_ratio   = screen_pt.x / vw
            y_ratio   = screen_pt.y / vh
            next if x_ratio < 0 || x_ratio > 1 || y_ratio < 0 || y_ratio > 1
            marker_positions << { 'marker_id' => mid, 'name' => name, 'x' => x_ratio.round(4), 'y' => y_ratio.round(4) }
          rescue; end
        end

        # Exporter l'image
        plan_path = File.join(tmp_dir, 'floorplan.jpg')
        view.write_image({ filename: plan_path, width: 2048, height: 2048, antialias: true, compression: 0.9, transparent: false })

        # Restaurer
        begin
          model.pages.selected_page = original_page if original_page
          view.camera = original_camera
          view.refresh
        rescue; end
        markers_hidden.each    { |e| e.visible = true rescue nil }
        link_lines_hidden.each { |e| e.visible = true rescue nil }
        link_layer.visible = link_layer_was_visible if link_layer rescue nil

        return { 'status' => 'error', 'error' => 'Export image échoué' } unless File.exist?(plan_path)

        # Uploader
        uri  = URI("#{BACKEND_URL}/api/upload-floorplan")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true; http.read_timeout = 60

        boundary   = "IZI360FP#{Time.now.to_i}"
        body_parts = []
        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"project_name\"\r\n\r\n#{project_name}"
        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"marker_positions\"\r\n\r\n#{marker_positions.to_json}"
        data = File.binread(plan_path)
        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"floorplan\"; filename=\"floorplan.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n#{data}"
        body_parts << "--#{boundary}--"
        body = body_parts.map { |p| p.force_encoding('BINARY') }.join("\r\n".force_encoding('BINARY'))

        req = Net::HTTP::Post.new(uri.path)
        req['Authorization']  = "Bearer #{activation_key}"
        req['Content-Type']   = "multipart/form-data; boundary=#{boundary}"
        req['Content-Length'] = body.bytesize.to_s
        req.body = body

        JSON.parse(http.request(req).body)
      rescue => e
        { 'status' => 'error', 'error' => e.message }
      ensure
        File.delete(plan_path) rescue nil if defined?(plan_path)
      end

      # ── Envoyer la requête de calcul des hotspots ────────────
      def self.send_hotspot_request(activation_key, all_data)
        uri  = URI("#{BACKEND_URL}/api/compute-hotspots")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.read_timeout = 30

        req = Net::HTTP::Post.new(uri.path)
        req['Authorization'] = "Bearer #{activation_key}"
        req['Content-Type']  = 'application/json'
        req.body = all_data.to_json

        JSON.parse(http.request(req).body)
      rescue => e
        { 'status' => 'error', 'error' => e.message }
      end

      # ── Fenêtre de résultat ───────────────────────────────────
      def self.show_result_dialog(success, errors, all_data, hotspots_count = 0, floorplan_exported = false)
        dialog = UI::HtmlDialog.new(
          dialog_title: 'IZI360 — Export terminé',
          scrollable:   false,
          resizable:    false,
          width:        420,
          height:       300,
          left:         200,
          top:          200,
          style:        UI::HtmlDialog::STYLE_DIALOG
        )

        errors_html   = errors.empty? ? '' :
          "<div class='err'>⚠ #{errors.count} erreur(s) :<br>#{errors.map{|e| e.gsub('<','&lt;')}.join('<br>')}</div>"
        hotspots_html = hotspots_count > 0 ?
          "<div class='hs'>🔗 #{hotspots_count} hotspot(s) de navigation créés automatiquement</div>" :
          (all_data['links'].any? ? "<div class='hs warn'>⚠ Hotspots non calculés — vérifiez les liens</div>" : '')
        floorplan_html = floorplan_exported ?
          "<div class='fp'>🗺 Plan intégré à la visite</div>" :
          "<div class='fp warn'>Pas de scène FLOORPLAN détectée</div>"

        html = <<~HTML
          <!DOCTYPE html><html><head><meta charset="UTF-8">
          <style>
            *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
            body{background:#1a1a2e;color:#f0f2f7;padding:28px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;height:100vh;text-align:center}
            .icon{font-size:36px}
            h2{font-size:17px;font-weight:700;color:#22c55e}
            .sub{font-size:13px;color:#9ca3af}
            .hs{font-size:12px;color:#60a5fa;line-height:1.5}
            .hs.warn{color:#f59e0b}
            .fp{font-size:12px;color:#22c55e}
            .fp.warn{color:#4b5563}
            .err{font-size:12px;color:#ef4444;line-height:1.6}
            .btn{background:#1d4ed8;color:#fff;border:none;border-radius:10px;padding:12px 28px;font-size:14px;font-weight:700;cursor:pointer;margin-top:4px}
            .btn:hover{background:#1e40af}
          </style></head><body>
          <div class="icon">🎉</div>
          <h2>Export terminé !</h2>
          <div class="sub">#{success.count} panorama(s) exporté(s) avec succès</div>
          #{hotspots_html}
          #{floorplan_html}
          #{errors_html}
          <button class="btn" onclick="sketchup.open_app()">▶ Ouvrir IZI360</button>
          </body></html>
        HTML

        dialog.set_html(html)
        dialog.add_action_callback('open_app') { |_|
          UI.openURL(IZI360_ACCOUNT_URL)
          dialog.close
        }
        dialog.show
      end

    end
  end
end
