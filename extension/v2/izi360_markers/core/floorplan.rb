# IZI360 Markers — core/floorplan.rb
# Détecte la scène FLOORPLAN, exporte l'image et calcule les positions des markers

module IZI360
  module Markers
    module Floorplan

      FLOORPLAN_SCENE_NAME = 'FLOORPLAN'
      EXPORT_SIZE          = 2048
      BACKEND_URL          = 'https://izi360-backend-694882487700.europe-west1.run.app'

      # ── Détecter si une scène FLOORPLAN existe ───────────────
      def self.exists?(model)
        model.pages.any? { |p| p.name.upcase == FLOORPLAN_SCENE_NAME }
      end

      # ── Exporter le plan et calculer les positions ───────────
      def self.export(model, markers, tmp_dir, activation_key, project_name)
        page = model.pages.find { |p| p.name.upcase == FLOORPLAN_SCENE_NAME }
        return nil unless page

        view = model.active_view

        # Sauvegarder l'état actuel
        original_camera = view.camera.clone
        original_page   = model.pages.selected_page

        # Naviguer vers la scène FLOORPLAN
        model.pages.selected_page = page
        view.refresh
        sleep(0.1) rescue nil

        # Vérifier la projection parallèle
        unless view.camera.is_2d? || !view.camera.perspective?
          # Forcer la projection parallèle
          view.camera.perspective = false
          view.refresh
          sleep(0.05) rescue nil
        end

        # Capturer les coordonnées AVANT l'export
        # (même état de vue = même résultat)
        marker_positions = capture_marker_positions(model, markers, view)

        # Exporter l'image du plan
        plan_path = File.join(tmp_dir, 'floorplan.jpg')
        view.write_image({
          filename:    plan_path,
          width:       EXPORT_SIZE,
          height:      EXPORT_SIZE,
          antialias:   true,
          compression: 0.9,
          transparent: false,
        })

        # Restaurer la caméra originale
        begin
          model.pages.selected_page = original_page if original_page
          view.camera = original_camera
          view.refresh
        rescue; end

        return nil unless File.exist?(plan_path)

        # Uploader le plan vers le backend
        result = upload_floorplan(plan_path, activation_key, project_name, marker_positions)
        File.delete(plan_path) rescue nil

        result
      end

      # ── Capturer les positions normalisées des markers ───────
      def self.capture_marker_positions(model, markers, view)
        positions = []
        vw = view.vpwidth.to_f
        vh = view.vpheight.to_f

        markers.each do |marker_inst|
          marker_hash = Marker.to_hash(marker_inst)
          pos_3d      = marker_inst.transformation.origin

          begin
            # Projeter la position 3D en coordonnées écran
            screen_pt = view.screen_coords(pos_3d)

            # Normaliser entre 0 et 1
            x_ratio = screen_pt.x / vw
            y_ratio = screen_pt.y / vh

            # Ignorer les markers hors cadre
            next if x_ratio < 0 || x_ratio > 1 || y_ratio < 0 || y_ratio > 1

            positions << {
              'marker_id' => marker_hash['marker_id'],
              'name'      => marker_hash['name'],
              'x'         => x_ratio.round(4),
              'y'         => y_ratio.round(4),
            }
          rescue => e
            puts "[IZI360 FLOORPLAN] Erreur position marker #{marker_hash['name']}: #{e.message}"
          end
        end

        positions
      end

      # ── Uploader le plan vers le backend ─────────────────────
      def self.upload_floorplan(plan_path, activation_key, project_name, marker_positions)
        uri  = URI("#{BACKEND_URL}/api/upload-floorplan")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.read_timeout = 60

        boundary   = "IZI360FP#{Time.now.to_i}"
        body_parts = []

        pname = project_name.to_s.encode('UTF-8', invalid: :replace, undef: :replace)
        body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"project_name\"\r\n\r\n#{pname}"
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
      end

    end
  end
end
