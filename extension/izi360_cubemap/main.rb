# IZI360 — main.rb
require 'sketchup'
require 'net/http'
require 'net/https'
require 'json'
require 'tempfile'
require 'uri'

module IZI360
  module Exporter

    BACKEND_URL         = 'https://izi360-backend-694882487700.europe-west1.run.app'
    IZI360_ACCOUNT_URL  = 'https://lc360-5d3e9.web.app/account'
    ACTIVATION_KEY_PREF = 'IZI360_activation_key'
    FACE_SIZE           = 2048

    def self.save_activation_key(key)
      Sketchup.write_default('IZI360', ACTIVATION_KEY_PREF, key)
    end

    def self.load_activation_key
      Sketchup.read_default('IZI360', ACTIVATION_KEY_PREF, nil)
    end

    def self.clear_activation_key
      Sketchup.write_default('IZI360', ACTIVATION_KEY_PREF, nil)
    end

    def self.fetch_user_status(activation_key)
      uri  = URI("#{BACKEND_URL}/api/user-status")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl      = true
      http.read_timeout = 10
      req = Net::HTTP::Get.new(uri.path)
      req['Authorization'] = "Bearer #{activation_key}"
      JSON.parse(http.request(req).body)
    rescue
      nil
    end

    def self.get_scenes
      model = Sketchup.active_model
      pages = model.pages
      return [] if pages.nil? || pages.count == 0
      pages.map { |p| p.name }
    end

    def self.capture_cubemap(scene_name, tmp_dir)
      model  = Sketchup.active_model
      pages  = model.pages
      page   = pages.find { |p| p.name == scene_name }
      return nil unless page

      pages.selected_page = page
      model.active_view.refresh
      # Laisser SketchUp appliquer les paramètres de la scène
      sleep(0.1) rescue nil
      # Activer "Utiliser le soleil pour les ombres" APRÈS chargement de la scène
      begin
        shadow_info = model.shadow_info
        shadow_info['UseSunForAllShading'] = true if shadow_info
        model.active_view.refresh
      rescue
      end

      view   = model.active_view
      cam    = view.camera
      origin = cam.eye

      directions = {
        'front'  => [Geom::Vector3d.new(0,  1,  0), Geom::Vector3d.new(0, 0, 1)],
        'back'   => [Geom::Vector3d.new(0, -1,  0), Geom::Vector3d.new(0, 0, 1)],
        'left'   => [Geom::Vector3d.new(-1, 0,  0), Geom::Vector3d.new(0, 0, 1)],
        'right'  => [Geom::Vector3d.new( 1, 0,  0), Geom::Vector3d.new(0, 0, 1)],
        'top'    => [Geom::Vector3d.new(0,  0,  1), Geom::Vector3d.new(0, 1, 0)],
        'bottom' => [Geom::Vector3d.new(0,  0, -1), Geom::Vector3d.new(0,-1, 0)],
      }

      face_paths = {}
      directions.each do |face_name, (target_dir, up_dir)|
        target  = origin.offset(target_dir, 100)
        new_cam = Sketchup::Camera.new(origin, target, up_dir)
        new_cam.fov         = 90
        new_cam.perspective = true
        view.camera = new_cam
        view.refresh
        path = File.join(tmp_dir, "#{scene_name}_#{face_name}.jpg")
        view.write_image({ :filename => path, :width => FACE_SIZE, :height => FACE_SIZE, :antialias => true, :compression => 0.9, :transparent => false })
        face_paths[face_name] = path
      end

      view.camera = cam
      view.refresh
      face_paths
    end

    def self.upload_to_backend(face_paths, activation_key, project_name, scene_name)
      uri  = URI("#{BACKEND_URL}/api/stitch-cubemap")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl      = true
      http.read_timeout = 120

      boundary   = "IZI360#{Time.now.to_i}"
      body_parts = []

      pname = project_name.to_s.encode('UTF-8', invalid: :replace, undef: :replace)
      sname = scene_name.to_s.encode('UTF-8', invalid: :replace, undef: :replace)
      body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"project_name\"\r\n\r\n#{pname}"
      body_parts << "--#{boundary}\r\nContent-Disposition: form-data; name=\"scene_name\"\r\n\r\n#{sname}"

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

    # ── Fenêtre sélection scènes ─────────────────────────────────
    def self.show_scene_selector(scenes, default_name)
      # Lire infos plan sauvegardées localement
      saved_plan       = Sketchup.read_default('IZI360', 'user_plan', nil)
      saved_remaining  = Sketchup.read_default('IZI360', 'exports_remaining', nil)
      saved_used       = Sketchup.read_default('IZI360', 'exports_used', nil)
      saved_limit      = Sketchup.read_default('IZI360', 'exports_limit', nil)
      saved_proj_count = Sketchup.read_default('IZI360', 'projects_count', nil)
      saved_proj_rem   = Sketchup.read_default('IZI360', 'projects_remaining', nil)
      saved_proj_limit = Sketchup.read_default('IZI360', 'projects_limit', nil)

      if saved_plan == 'pro'
        badge_html = '<div class="badge pro">⭐ Plan PRO — Exports et visites illimités</div>'
      elsif saved_remaining && saved_proj_count
        exp_rem  = saved_remaining.to_i
        exp_used = saved_used.to_i
        exp_lim  = saved_limit.to_i
        prj_cnt  = saved_proj_count.to_i
        prj_rem  = saved_proj_rem.to_i
        prj_lim  = saved_proj_limit.to_i
        cls      = (exp_rem <= 2 || prj_rem == 0) ? 'warn' : 'ok'
        badge_html = "<div class=\"badge #{cls}\">📊 Exports : #{exp_used}/#{exp_lim} ce mois (#{exp_rem} restant(s))<br>🏠 Visites : #{prj_cnt}/#{prj_lim} (#{prj_rem} restant(s))</div>"
      elsif saved_remaining
        exp_rem  = saved_remaining.to_i
        exp_used = saved_used.to_i
        exp_lim  = saved_limit.to_i
        cls      = exp_rem <= 2 ? 'warn' : 'ok'
        badge_html = "<div class=\"badge #{cls}\">📊 #{exp_used}/#{exp_lim} exports ce mois — #{exp_rem} restant(s)</div>"
      else
        badge_html = ''
      end

      result      = nil
      scenes_json = scenes.map { |s| s.gsub("'", "\\'") }.inspect

      dialog = UI::HtmlDialog.new(
        dialog_title: 'IZI360 — Exporter en 360°',
        scrollable:   false,
        resizable:    true,
        width:        480,
        height:       620,
        left:         200,
        top:          100,
        style:        UI::HtmlDialog::STYLE_DIALOG
      )

      html = <<~HTML
        <!DOCTYPE html><html><head><meta charset="UTF-8">
        <style>
          *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
          body{background:#1a1a2e;color:#f0f2f7;padding:20px;display:flex;flex-direction:column;height:100vh}
          h2{font-size:16px;font-weight:700;margin-bottom:12px;color:#fff}
          .badge{font-size:12px;font-weight:600;padding:6px 12px;border-radius:8px;margin-bottom:12px;text-align:center}
          .badge.pro{background:rgba(245,158,11,.15);color:#f59e0b;border:1px solid rgba(245,158,11,.3)}
          .badge.ok{background:rgba(29,78,216,.15);color:#60a5fa;border:1px solid rgba(29,78,216,.3)}
          .badge.warn{background:rgba(245,158,11,.15);color:#f59e0b;border:1px solid rgba(245,158,11,.3)}
          label{display:block;font-size:12px;color:#9ca3af;margin-bottom:6px}
          input{width:100%;padding:9px 12px;border-radius:8px;border:1px solid #2d2d4e;background:#0f1117;color:#fff;font-size:14px;margin-bottom:14px;outline:none}
          input:focus{border-color:#1d4ed8}
          .lbl{font-size:12px;color:#9ca3af;margin-bottom:6px}
          .sel-all{font-size:12px;color:#1d4ed8;cursor:pointer;margin-bottom:8px;display:inline-block}
          .btn-pro{width:100%;padding:8px;border-radius:8px;border:1px solid rgba(245,158,11,.4);background:rgba(245,158,11,.1);color:#f59e0b;font-size:12px;font-weight:700;cursor:pointer;margin-bottom:10px}
          .btn-pro:hover{background:rgba(245,158,11,.2)}
          .list{display:flex;flex-direction:column;gap:8px;margin-bottom:12px;overflow-y:auto;flex:1}
          .item{display:flex;align-items:center;gap:12px;padding:10px 14px;border-radius:8px;border:2px solid #2d2d4e;background:#0f1117;cursor:pointer;transition:all .15s;user-select:none;flex-shrink:0}
          .item.sel{border-color:#1d4ed8;background:rgba(29,78,216,.1)}
          .item:hover{border-color:#3b5fc0}
          .chk{width:20px;height:20px;border-radius:5px;border:2px solid #4b5563;background:transparent;display:flex;align-items:center;justify-content:center;flex-shrink:0;font-size:13px}
          .item.sel .chk{background:#1d4ed8;border-color:#1d4ed8}
          .name{font-size:14px;font-weight:500;flex:1}
          .btns{display:flex;gap:10px;flex-shrink:0;padding-top:8px}
          .btn{flex:1;padding:11px;border-radius:8px;border:none;font-size:14px;font-weight:700;cursor:pointer}
          .cancel{background:#2d2d4e;color:#9ca3af}.cancel:hover{background:#3d3d5e}
          .export{background:#1d4ed8;color:#fff}.export:hover{background:#1e40af}
        </style></head><body>
        <h2>Exporter vers IZI360</h2>
        #{badge_html}
        <label>Nom du projet</label>
        <input type="text" id="pname" value="#{default_name}" placeholder="Nom du projet...">
        #{saved_plan == 'pro' ? '' : '<button class="btn-pro" onclick="sketchup.open_pro()">⭐ Passer en PRO</button>'}
        <div class="lbl">Scènes à exporter</div>
        <span class="sel-all" onclick="toggleAll()">Tout sélectionner / désélectionner</span>
        <div class="list" id="list"></div>
        <div class="btns">
          <button class="btn cancel" onclick="sketchup.cancel()">Annuler</button>
          <button class="btn export" onclick="go()">▶ Exporter</button>
        </div>
        <script>
          const scenes=#{scenes_json}, sel=new Set(), list=document.getElementById('list');
          scenes.forEach(s=>{
            const d=document.createElement('div');
            d.className='item'; d.dataset.name=s;
            d.innerHTML='<div class="chk"></div><span class="name">'+s+'</span>';
            d.onclick=()=>{
              if(sel.has(s)){sel.delete(s);d.classList.remove('sel');d.querySelector('.chk').textContent='';}
              else{sel.add(s);d.classList.add('sel');d.querySelector('.chk').textContent='✓';}
            };
            list.appendChild(d);
          });
          function toggleAll(){
            const all=sel.size===scenes.length;
            document.querySelectorAll('.item').forEach(d=>{
              const s=d.dataset.name;
              if(all){sel.delete(s);d.classList.remove('sel');d.querySelector('.chk').textContent='';}
              else{sel.add(s);d.classList.add('sel');d.querySelector('.chk').textContent='✓';}
            });
          }
          function go(){
            const n=document.getElementById('pname').value.trim();
            if(!n){alert('Veuillez saisir un nom de projet.');return;}
            if(sel.size===0){alert('Veuillez sélectionner au moins une scène.');return;}
            sketchup.export_scenes(n,JSON.stringify(Array.from(sel)));
          }
        </script></body></html>
      HTML

      dialog.set_html(html)
      dialog.add_action_callback('open_pro')      { |_| UI.openURL('https://lc360-5d3e9.web.app/upgrade') }
      dialog.add_action_callback('cancel')        { |_| result = nil; dialog.close }
      dialog.add_action_callback('export_scenes') { |_, name, sj| result = { project_name: name, scenes: JSON.parse(sj) }; dialog.close }
      dialog.show_modal
      result
    end

    # ── Fenêtre résultat finale ──────────────────────────────────
    def self.show_result_dialog(success_count, errors, exports_remaining, exports_used, exports_limit)
      exports_html = ''
      unless exports_remaining.nil?
        r = exports_remaining.to_i
        u = exports_used.to_i
        l = exports_limit.to_i
        if r == 0
          exports_html = "<div class='exp warn'>⚠ Plus d'exports gratuits ce mois-ci (#{u}/#{l}).<br>Passez en PRO pour continuer.</div>"
        elsif r <= 2
          exports_html = "<div class='exp warn'>⚠ Il vous reste #{r} export(s) gratuit(s) ce mois-ci.</div>"
        else
          exports_html = "<div class='exp'>📊 #{u}/#{l} exports utilisés — #{r} restant(s) ce mois.</div>"
        end
      end

      errors_html = ''
      unless errors.empty?
        errors_html = "<div class='err'>⚠ #{errors.count} erreur(s):<br>" + errors.map{|e| e.gsub('<','&lt;')}.join('<br>') + '</div>'
      end

      dialog = UI::HtmlDialog.new(
        dialog_title: 'IZI360 — Export terminé',
        scrollable:   false,
        resizable:    false,
        width:        400,
        height:       260,
        left:         200,
        top:          200,
        style:        UI::HtmlDialog::STYLE_DIALOG
      )

      html = <<~HTML
        <!DOCTYPE html><html><head><meta charset="UTF-8">
        <style>
          *{box-sizing:border-box;margin:0;padding:0;font-family:-apple-system,Arial,sans-serif}
          body{background:#1a1a2e;color:#f0f2f7;padding:28px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px;height:100vh;text-align:center}
          .icon{font-size:36px}
          h2{font-size:17px;font-weight:700;color:#22c55e}
          .sub{font-size:13px;color:#9ca3af}
          .exp{font-size:12px;color:#6b7280;line-height:1.5}
          .exp.warn{color:#f59e0b}
          .err{font-size:12px;color:#ef4444;line-height:1.6}
          .btn{background:#1d4ed8;color:#fff;border:none;border-radius:10px;padding:12px 28px;font-size:14px;font-weight:700;cursor:pointer;margin-top:4px}
          .btn:hover{background:#1e40af}
        </style></head><body>
        <div class="icon">🎉</div>
        <h2>Export terminé !</h2>
        <div class="sub">#{success_count} panorama(s) exporté(s) avec succès</div>
        #{errors_html}
        #{exports_html}
        <button class="btn" onclick="sketchup.open_app()">▶ Ouvrir IZI360</button>
        </body></html>
      HTML

      dialog.set_html(html)
      dialog.add_action_callback('open_app') { |_| UI.openURL(IZI360_ACCOUNT_URL); dialog.close }
      dialog.show
    end

    # ── Interface principale ─────────────────────────────────────
    def self.show_dialog
      activation_key = load_activation_key

      unless activation_key
        choice = UI.messagebox(
          "Bienvenue dans IZI360 !\n\nVous avez besoin d'une clé d'activation.\n\n" +
          "1. Connectez-vous sur IZI360\n2. Allez dans Mon compte\n3. Copiez votre clé\n\n" +
          "Voulez-vous ouvrir IZI360 maintenant ?", MB_YESNO
        )
        if choice == IDYES
          UI.openURL(IZI360_ACCOUNT_URL)
          return
        end
        results = UI.inputbox(['Cle d activation IZI360'], [''], 'IZI360 - Activation')
        return unless results
        input_key = results[0].strip
        if input_key.empty? || !input_key.start_with?('sk_')
          UI.messagebox("Clé invalide. Elle doit commencer par 'sk_'.")
          return
        end
        activation_key = input_key
        save_activation_key(activation_key)
        UI.messagebox("✓ Clé enregistrée !")
      end

      scenes = get_scenes
      if scenes.empty?
        UI.messagebox("Aucune scène trouvée.\n\nCréez des scènes via Affichage > Animation > Ajouter une scène.")
        return
      end

      # Récupérer le statut utilisateur en temps réel
      status = fetch_user_status(activation_key)
      if status && status['status'] == 'success'
        Sketchup.write_default('IZI360', 'user_plan',          status['user_plan'].to_s)
        Sketchup.write_default('IZI360', 'exports_remaining',  status['exports_remaining'].to_s)
        Sketchup.write_default('IZI360', 'exports_used',       status['exports_used'].to_s)
        Sketchup.write_default('IZI360', 'exports_limit',      status['exports_limit'].to_s)
        Sketchup.write_default('IZI360', 'projects_count',     status['projects_count'].to_s)
        Sketchup.write_default('IZI360', 'projects_remaining', status['projects_remaining'].to_s)
        Sketchup.write_default('IZI360', 'projects_limit',     status['projects_limit'].to_s)
        Sketchup.write_default('IZI360', 'scenes_free_limit',  status['scenes_free_limit'].to_s)
      end

      model_name = File.basename(Sketchup.active_model.path || 'Mon projet', '.*')
      result     = show_scene_selector(scenes, model_name)
      return unless result

      project_name    = result[:project_name]
      selected_scenes = result[:scenes]
      return if project_name.empty? || selected_scenes.empty?

      # Export silencieux — aucune fenêtre pendant le traitement
      tmp_dir  = Dir.mktmpdir('izi360_')
      errors   = []
      success  = []
      last_res = {}

      selected_scenes.each do |scene_name|
        face_paths = capture_cubemap(scene_name, tmp_dir)
        unless face_paths
          errors << "#{scene_name} : capture échouée"
          next
        end

        res = upload_to_backend(face_paths, activation_key, project_name, scene_name)

        if res['status'] == 'success'
          success  << scene_name
          last_res  = res
          # Sauvegarder localement
          Sketchup.write_default('IZI360', 'user_plan',          res['user_plan'].to_s)
          Sketchup.write_default('IZI360', 'exports_remaining',  res['exports_remaining'].to_s)
          Sketchup.write_default('IZI360', 'exports_used',       res['exports_used'].to_s)
          Sketchup.write_default('IZI360', 'exports_limit',      res['exports_limit'].to_s)
          Sketchup.write_default('IZI360', 'projects_count',     res['projects_count'].to_s)
          Sketchup.write_default('IZI360', 'projects_remaining', res['projects_remaining'].to_s)
          Sketchup.write_default('IZI360', 'projects_limit',     res['projects_limit'].to_s)
        else
          errors << "#{scene_name} : #{res['error'] || 'Erreur inconnue'}"
          clear_activation_key if res['error'].to_s =~ /Clé|invalide|révoquée/
        end

        face_paths.values.each { |p| File.delete(p) rescue nil }
      end

      # Fenêtre résultat
      show_result_dialog(
        success.count,
        errors,
        last_res['exports_remaining'],
        last_res['exports_used'],
        last_res['exports_limit']
      )

    rescue => e
      UI.messagebox("Erreur : #{e.message}")
    ensure
      FileUtils.remove_entry(tmp_dir) rescue nil if defined?(tmp_dir)
    end

    unless file_loaded?(__FILE__)
      UI.menu('Extensions').add_item('IZI360 — Exporter en 360°') { IZI360::Exporter.show_dialog }
      file_loaded(__FILE__)
    end

  end
end
