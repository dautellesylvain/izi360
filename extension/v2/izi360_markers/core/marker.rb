# IZI360 Markers — core/marker.rb
# Gestion des markers (placement, lecture, attributs)

module IZI360
  module Markers
    module Marker

      CAMERA_HEIGHT_DEFAULT = 1600 # mm (1.6m)
      MARKER_COLOR = Sketchup::Color.new(152, 0, 255)

      # ── Créer ou récupérer la définition du composant marker ──
      def self.ensure_definition(model)
        defn = model.definitions[MARKER_DEF_NAME]
        return defn if defn

        defn     = model.definitions.add(MARKER_DEF_NAME)
        entities = defn.entities

        # Créer le matériau violet
        mat = model.materials.add('IZI360_violet')
        mat.color = MARKER_COLOR

        h = CAMERA_HEIGHT_DEFAULT.mm  # hauteur des yeux
        s = 200.mm                    # demi-côté de la base de la pyramide

        # ── Pyramide inversée ──────────────────────────────────
        # Base carrée en haut (à hauteur des yeux)
        base = [
          Geom::Point3d.new(-s, -s, h),
          Geom::Point3d.new( s, -s, h),
          Geom::Point3d.new( s,  s, h),
          Geom::Point3d.new(-s,  s, h),
        ]
        # Pointe en bas (au sol)
        tip = Geom::Point3d.new(0, 0, 0)

        # Face du dessus (base carrée)
        top_face = entities.add_face(base)
        top_face.material     = mat if top_face
        top_face.back_material = mat if top_face

        # 4 faces latérales
        4.times do |i|
          a = base[i]
          b = base[(i + 1) % 4]
          face = entities.add_face([a, b, tip]) rescue nil
          if face
            face.material      = mat
            face.back_material = mat
          end
        end

        # ── Flèche directionnelle dans la base ────────────────
        # Centrée sur la base, pointe vers +Y (direction de référence)
        arrow_z   = h + 2.mm  # légèrement au-dessus de la base
        arrow_tip = Geom::Point3d.new(  0,      s + 80.mm, arrow_z)
        arrow_l   = Geom::Point3d.new(-60.mm,   s - 60.mm, arrow_z)
        arrow_r   = Geom::Point3d.new( 60.mm,   s - 60.mm, arrow_z)
        arrow_bl  = Geom::Point3d.new(-30.mm,   s - 130.mm, arrow_z)
        arrow_br  = Geom::Point3d.new( 30.mm,   s - 130.mm, arrow_z)

        arrow_face = entities.add_face([arrow_tip, arrow_l, arrow_bl, arrow_br, arrow_r]) rescue nil
        if arrow_face
          arrow_face.material      = Sketchup::Color.new(255, 255, 255)
          arrow_face.back_material = Sketchup::Color.new(255, 255, 255)
        end

        # Colorier toutes les arêtes en violet
        entities.each do |e|
          e.color = MARKER_COLOR if e.is_a?(Sketchup::Edge) rescue nil
        end

        defn
      end

      # ── Placer un marker à une position donnée ───────────────
      def self.place(model, position, name: nil)
        defn      = ensure_definition(model)
        entities  = model.active_entities
        transform = Geom::Transformation.new(position)
        instance  = entities.add_instance(defn, transform)

        # ID unique
        marker_id = "marker_#{Time.now.to_i}_#{rand(9999)}"
        num       = count(model) + 1
        name    ||= "Marker #{num}"

        # Stocker les attributs dans le dictionnaire IZI360
        set_attr(instance, 'marker_id',     marker_id)
        set_attr(instance, 'name',          name)
        set_attr(instance, 'number',        num)
        set_attr(instance, 'camera_height', CAMERA_HEIGHT_DEFAULT)
        set_attr(instance, 'export',        true)
        set_attr(instance, 'preset',        'default')
        set_attr(instance, 'links',         '[]')

        instance.name = name

        # Ajouter une étiquette numérotée visible dans SketchUp
        add_label(model, instance, num, name)

        instance
      end

      # ── Ajouter une étiquette numérotée sur le marker ───────
      def self.add_label(model, instance, num, name)
        pos = instance.transformation.origin
        # Point au-dessus du marker
        label_pt = Geom::Point3d.new(pos.x, pos.y, pos.z + (CAMERA_HEIGHT_DEFAULT + 300).mm)
        begin
          text = model.active_entities.add_text("[#{num}] #{name}", label_pt)
          text.set_attribute('IZI360_label', 'marker_id', instance.get_attribute(DICT_NAME, 'marker_id'))
        rescue
        end
      end

      # ── Mettre à jour l'étiquette d'un marker ────────────────
      def self.update_label(model, instance)
        mid  = get_attr(instance, 'marker_id')
        name = get_attr(instance, 'name')
        num  = get_attr(instance, 'number') || 1
        # Supprimer l'ancienne étiquette
        old = model.active_entities.select { |e|
          e.is_a?(Sketchup::Text) && e.get_attribute('IZI360_label', 'marker_id') == mid
        }
        model.active_entities.erase_entities(old) unless old.empty?
        # Recréer
        add_label(model, instance, num, name)
      end

      # ── Masquer/afficher les étiquettes ──────────────────────
      def self.hide_labels(model)
        model.active_entities.select { |e|
          e.is_a?(Sketchup::Text) && !e.get_attribute('IZI360_label', 'marker_id').nil?
        }.each { |e| e.visible = false rescue nil }
      end

      def self.show_labels(model)
        model.active_entities.select { |e|
          e.is_a?(Sketchup::Text) && !e.get_attribute('IZI360_label', 'marker_id').nil?
        }.each { |e| e.visible = true rescue nil }
      end

      # ── Lire les attributs d'un marker ───────────────────────
      def self.get_attr(instance, key)
        instance.get_attribute(DICT_NAME, key)
      end

      def self.set_attr(instance, key, value)
        instance.set_attribute(DICT_NAME, key, value)
      end

      # ── Vérifier si une entité est un marker IZI360 ──────────
      def self.marker?(entity)
        return false unless entity.is_a?(Sketchup::ComponentInstance)
        !entity.get_attribute(DICT_NAME, 'marker_id').nil?
      end

      # ── Récupérer tous les markers du modèle ─────────────────
      def self.all(model)
        model.active_entities.select { |e| marker?(e) }
      end

      # ── Compter les markers ───────────────────────────────────
      def self.count(model)
        all(model).count
      end

      # ── Récupérer un marker par son ID ───────────────────────
      def self.find_by_id(model, marker_id)
        all(model).find { |e| get_attr(e, 'marker_id') == marker_id }
      end

      # ── Sérialiser un marker en Hash ─────────────────────────
      def self.to_hash(instance)
        t         = instance.transformation
        pos       = t.origin
        # Extraire le yaw depuis la transformation
        # yaxis = direction de la flèche du marker = référence 0°
        y_axis  = t.yaxis
        yaw_rad = Math.atan2(y_axis.x, y_axis.y)
        yaw_deg = yaw_rad * 180.0 / Math::PI

        puts "[IZI360] marker=#{get_attr(instance,'name')} yaxis=(#{y_axis.x.round(3)},#{y_axis.y.round(3)}) yaw_deg=#{yaw_deg.round(2)}"

        {
          'marker_id'     => get_attr(instance, 'marker_id'),
          'name'          => get_attr(instance, 'name') || instance.name,
          'position'      => { 'x' => pos.x.to_mm, 'y' => pos.y.to_mm, 'z' => pos.z.to_mm },
          'camera_height' => (get_attr(instance, 'camera_height') || CAMERA_HEIGHT_DEFAULT).to_f,
          'yaw_ref'       => yaw_deg.round(2),
          'export'        => get_attr(instance, 'export') != false,
          'preset'        => get_attr(instance, 'preset') || 'default',
        }
      end

    end
  end
end
