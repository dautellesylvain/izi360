import os
import uuid
import tempfile
import base64
import json
from datetime import datetime, timezone
from flask import Flask, request, jsonify
from flask_cors import CORS
import py360convert
import cloudinary
import cloudinary.uploader
import cloudinary.api
import firebase_admin
from firebase_admin import credentials, firestore
from PIL import Image
import numpy as np

app = Flask(__name__)
CORS(app, origins=['https://lc360-5d3e9.web.app', 'http://localhost:5173'])

# ── Init Firebase Admin ──────────────────────────────────────────
firebase_admin.initialize_app()
db = firestore.client()

# ── Init Cloudinary ──────────────────────────────────────────────
cloudinary.config(
    cloud_name = os.environ['CLOUDINARY_CLOUD_NAME'],
    api_key    = os.environ['CLOUDINARY_API_KEY'],
    api_secret = os.environ['CLOUDINARY_API_SECRET'],
)

def get_limits():
    """Lire les limites depuis Firestore config/limits"""
    try:
        doc = db.collection('config').document('limits').get()
        if doc.exists:
            data = doc.to_dict()
            return {
                'scenes_free':   data.get('scenes_free', 8),
                'projects_free': data.get('projects_free', 3),
                'exports_free':  data.get('exports_free', 5),
            }
    except:
        pass
    return {'scenes_free': 8, 'projects_free': 3, 'exports_free': 5}

def verify_token(req):
    auth_header = req.headers.get('Authorization', '')
    if not auth_header.startswith('Bearer '):
        return None, 'Clé manquante'
    activation_key = auth_header.split('Bearer ')[1].strip()
    try:
        docs = list(db.collection('users').where('sketchupKey', '==', activation_key).limit(1).stream())
        if not docs:
            return None, 'Clé invalide ou révoquée'
        return docs[0].id, None
    except Exception as e:
        return None, str(e)

def load_face(file_storage, size=2048):
    img = Image.open(file_storage.stream).convert('RGB')
    img = img.resize((size, size), Image.LANCZOS)
    return np.array(img)

def flip_h(img):
    return np.fliplr(img)

def flip_v(img):
    return np.flipud(img)

def stitch_cubemap(faces_dict, out_width=4096):
    cube_list = [
        faces_dict['front'],
        flip_h(faces_dict['right']),
        flip_h(faces_dict['back']),
        faces_dict['left'],
        flip_h(faces_dict['top']),
        flip_h(flip_v(faces_dict['bottom'])),
    ]
    equi = py360convert.c2e(cube_list, h=out_width // 2, w=out_width, cube_format='list')
    return equi.astype(np.uint8)

@app.route('/api/stitch-cubemap', methods=['POST'])
def stitch_endpoint():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    project_name = request.form.get('project_name', 'Projet IZI360')
    scene_name   = request.form.get('scene_name', 'Scene')

    # ── Vérifications AVANT tout traitement ──────────────────────
    try:
        projects_ref = db.collection('projects')
        user_doc     = db.collection('users').document(uid).get()
        user_data    = user_doc.to_dict() if user_doc.exists else {}
        user_plan    = user_data.get('plan', 'free')

        # Vérifier si le projet existe déjà (mise à jour autorisée même en free)
        existing_check = list(projects_ref.where('ownerId', '==', uid).where('name', '==', project_name).limit(1).stream())
        is_update = len(existing_check) > 0

        limits = get_limits()

        if user_plan != 'pro' and not is_update:
            all_projects = list(projects_ref.where('ownerId', '==', uid).stream())
            if len(all_projects) >= limits['projects_free']:
                return jsonify({'status': 'error', 'error': f'Limite atteinte ({limits["projects_free"]} visites max en gratuit) — passez en PRO pour des visites illimitées.'}), 403

        if user_plan != 'pro':
            from datetime import datetime, timezone
            month_key = datetime.now(timezone.utc).strftime('%Y-%m')
            exports   = user_data.get('exports', {})
            count     = exports.get(month_key, 0)
            if count >= limits['exports_free']:
                return jsonify({'status': 'error', 'error': f'Limite mensuelle atteinte ({count}/{limits["exports_free"]} exports ce mois). Passez en PRO pour des exports illimités.'}), 403

        # Limite scènes par visite pour les free
        if user_plan != 'pro' and is_update:
            existing_proj = existing_check[0].to_dict()
            current_scenes = len(existing_proj.get('scenes', []))
            if current_scenes >= limits['scenes_free']:
                return jsonify({'status': 'error', 'error': f'Limite de scènes atteinte ({limits["scenes_free"]} scènes max en gratuit) — passez en PRO pour des scènes illimitées.'}), 403

    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Vérification échouée : {str(e)}'}), 500

    # ── Traitement images ─────────────────────────────────────────
    faces = {}
    for face in ['front', 'back', 'left', 'right', 'top', 'bottom']:
        f = request.files.get(face)
        if f is None:
            return jsonify({'status': 'error', 'error': f'Face manquante : {face}'}), 400
        faces[face] = load_face(f)

    try:
        equi = stitch_cubemap(faces, out_width=4096)
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Stitch échoué : {str(e)}'}), 500

    panorama_id = str(uuid.uuid4())
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(suffix='.jpg', delete=False) as tmp:
            tmp_path = tmp.name
            Image.fromarray(equi).save(tmp_path, 'JPEG', quality=92)

        result = cloudinary.uploader.upload(
            tmp_path,
            folder='lc360/projects/' + uid,
            public_id=panorama_id,
            resource_type='image',
            overwrite=True,
        )
        cloudinary_url = result['secure_url']
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Upload Cloudinary échoué : {str(e)}'}), 500
    finally:
        if tmp_path and os.path.exists(tmp_path):
            os.unlink(tmp_path)

    try:
        now_iso  = datetime.now(timezone.utc).isoformat()
        scene_id = f'scene_{int(datetime.now(timezone.utc).timestamp() * 1000)}'
        new_scene = {
            'id':        scene_id,
            'name':      scene_name,
            'imageUrl':  cloudinary_url,
            'hotspots':  [],
            'createdAt': now_iso,
        }

        print(f"[FIRESTORE] uid={uid} project_name={project_name} is_update={is_update}", flush=True)

        # Incrémenter le compteur d'exports mensuels pour les free
        if user_plan != 'pro':
            from datetime import datetime, timezone
            month_key = datetime.now(timezone.utc).strftime('%Y-%m')
            exports   = user_data.get('exports', {})
            count     = exports.get(month_key, 0)
            db.collection('users').document(uid).update({
                f'exports.{month_key}': count + 1
            })
            exports_remaining = max(0, 5 - (count + 1))
            exports_used      = count + 1
            exports_limit     = 5
        else:
            exports_remaining = None
            exports_used      = None
            exports_limit     = None

        if is_update:
            project_doc  = existing_check[0]
            project_data = project_doc.to_dict()
            scenes       = project_data.get('scenes', [])

            # Vérifier si une scène du même nom existe déjà → remplacer
            scene_replaced = False
            for i, s in enumerate(scenes):
                if s.get('name', '').strip().lower() == scene_name.strip().lower():
                    # Remplacer l'imageUrl en conservant les hotspots et réglages
                    scenes[i] = {**s, 'imageUrl': cloudinary_url}
                    scene_replaced = True
                    print(f"[FIRESTORE] replaced scene '{scene_name}' in project", flush=True)
                    break

            if not scene_replaced:
                scenes.append(new_scene)
                print(f"[FIRESTORE] added new scene '{scene_name}' to project", flush=True)

            projects_ref.document(project_doc.id).update({
                'scenes':    scenes,
                'updatedAt': firestore.SERVER_TIMESTAMP,
            })
            project_id = project_doc.id
            print(f"[FIRESTORE] updated project {project_id}", flush=True)
        else:
            project_id = projects_ref.document().id
            projects_ref.document(project_id).set({
                'id':          project_id,
                'name':        project_name,
                'description': '',
                'location':    'sketchup',
                'ownerId':     uid,
                'status':      'draft',
                'scenes':      [new_scene],
                'createdAt':   firestore.SERVER_TIMESTAMP,
                'updatedAt':   firestore.SERVER_TIMESTAMP,
            })
            print(f"[FIRESTORE] created project {project_id}", flush=True)

    except Exception as e:
        print(f"[FIRESTORE ERROR] {str(e)}", flush=True)
        return jsonify({'status': 'error', 'error': f'Firestore échoué : {str(e)}'}), 500

    # Compter les projets pour les free
    projects_count    = None
    projects_remaining = None
    projects_limit    = None
    if user_plan != 'pro':
        try:
            all_proj = list(db.collection('projects').where('ownerId', '==', uid).stream())
            projects_count     = len(all_proj)
            projects_limit     = 3
            projects_remaining = max(0, 3 - projects_count)
        except:
            pass

    return jsonify({
        'status':              'success',
        'panorama_id':         scene_id,
        'project_id':          project_id,
        'cloudinary_url':      cloudinary_url,
        'scene_name':          scene_name,
        'project_name':        project_name,
        'user_plan':           user_plan,
        'exports_remaining':   exports_remaining,
        'exports_used':        exports_used,
        'exports_limit':       exports_limit,
        'projects_count':      projects_count,
        'projects_remaining':  projects_remaining,
        'projects_limit':      projects_limit,
    })


@app.route('/api/user-status', methods=['GET'])
def user_status():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    try:
        limits    = get_limits()
        user_doc  = db.collection('users').document(uid).get()
        user_data = user_doc.to_dict() if user_doc.exists else {}
        user_plan = user_data.get('plan', 'free')

        from datetime import datetime, timezone
        month_key        = datetime.now(timezone.utc).strftime('%Y-%m')
        exports_used     = user_data.get('exports', {}).get(month_key, 0)
        exports_limit    = limits['exports_free'] if user_plan != 'pro' else None
        exports_remaining = max(0, exports_limit - exports_used) if exports_limit else None

        all_projects      = list(db.collection('projects').where('ownerId', '==', uid).stream())
        projects_count    = len(all_projects)
        projects_limit    = limits['projects_free'] if user_plan != 'pro' else None
        projects_remaining = max(0, projects_limit - projects_count) if projects_limit else None

        return jsonify({
            'status':             'success',
            'user_plan':          user_plan,
            'exports_used':       exports_used,
            'exports_remaining':  exports_remaining,
            'exports_limit':      exports_limit,
            'projects_count':     projects_count,
            'projects_remaining': projects_remaining,
            'projects_limit':     projects_limit,
            'scenes_free_limit':  limits['scenes_free'],
        })
    except Exception as e:
        return jsonify({'status': 'error', 'error': str(e)}), 500

@app.route('/og/<token>', methods=['GET'])
def og_preview(token):
    """Retourne une page HTML avec balises Open Graph pour les crawlers sociaux"""
    try:
        projects = list(db.collection('projects')
            .where('shareToken', '==', token)
            .limit(1).stream())
        
        if not projects:
            return "Visite introuvable", 404
        
        project = projects[0].to_dict()
        name        = project.get('name', 'Visite virtuelle 360°')
        description = project.get('description', '') or "Découvrez cette visite virtuelle 360° interactive"
        scenes      = project.get('scenes', [])
        image_url   = scenes[0].get('imageUrl', '') if scenes else ''
        viewer_url  = f"https://lc360-5d3e9.web.app/view/{token}"

        html = f"""<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="UTF-8">
  <title>{name} — Visite virtuelle 360°</title>
  <meta property="og:type" content="website">
  <meta property="og:url" content="https://izi360-backend-694882487700.europe-west1.run.app/og/{token}">
  <meta property="og:title" content="{name} — Visite virtuelle 360°">
  <meta property="og:description" content="{description}">
  <meta property="og:image" content="{image_url}">
  <meta property="og:image:secure_url" content="{image_url}">
  <meta property="og:image:type" content="image/jpeg">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:site_name" content="IZI360">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="{name} — Visite virtuelle 360°">
  <meta name="twitter:description" content="{description}">
  <meta name="twitter:image" content="{image_url}">
</head>
<body style="font-family:sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#0f131e;color:#fff;">
  <div style="text-align:center;">
    <h1>{name}</h1>
    <p>{description}</p>
    <a href="{viewer_url}" style="display:inline-block;background:#1d4ed8;color:#fff;padding:14px 28px;border-radius:10px;text-decoration:none;font-weight:700;font-size:16px;margin-top:16px;">
      ▶ Voir la visite virtuelle
    </a>
  </div>
  <script>
    // Redirection uniquement pour les vrais navigateurs, pas les crawlers
    if (!navigator.userAgent.includes('facebookexternalhit') && !navigator.userAgent.includes('Twitterbot')) {{
      window.location.href = "{viewer_url}";
    }}
  </script>
</body>
</html>"""
        
        from flask import Response
        return Response(html, mimetype='text/html')
        
    except Exception as e:
        print(f"[OG ERROR] {str(e)}", flush=True)
        return str(e), 500


@app.route('/api/stitch-marker', methods=['POST'])
def stitch_marker_endpoint():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    project_name = request.form.get('project_name', 'Projet IZI360')
    marker_data_raw = request.form.get('marker_data', '{}')

    try:
        marker_data = json.loads(marker_data_raw)
    except:
        return jsonify({'status': 'error', 'error': 'marker_data JSON invalide'}), 400

    scene_name = marker_data.get('name', 'Marker')

    # Vérifications plan
    try:
        limits    = get_limits()
        projects_ref = db.collection('projects')
        user_doc  = db.collection('users').document(uid).get()
        user_data = user_doc.to_dict() if user_doc.exists else {}
        user_plan = user_data.get('plan', 'free')

        existing_check = list(projects_ref.where('ownerId', '==', uid).where('name', '==', project_name).limit(1).stream())
        is_update = len(existing_check) > 0

        if user_plan != 'pro' and not is_update:
            all_projects = list(projects_ref.where('ownerId', '==', uid).stream())
            if len(all_projects) >= limits['projects_free']:
                return jsonify({'status': 'error', 'error': f'Limite atteinte — passez en PRO.'}), 403

        if user_plan != 'pro':
            from datetime import datetime, timezone
            month_key = datetime.now(timezone.utc).strftime('%Y-%m')
            exports   = user_data.get('exports', {})
            count     = exports.get(month_key, 0)
            if count >= limits['exports_free']:
                return jsonify({'status': 'error', 'error': f'Limite mensuelle atteinte ({count}/{limits["exports_free"]} exports).'}), 403
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Vérification échouée : {str(e)}'}), 500

    # Charger les 6 faces
    faces = {}
    for face in ['front', 'back', 'left', 'right', 'top', 'bottom']:
        f = request.files.get(face)
        if f is None:
            return jsonify({'status': 'error', 'error': f'Face manquante : {face}'}), 400
        faces[face] = load_face(f)

    try:
        equi = stitch_cubemap(faces, out_width=4096)
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Stitch échoué : {str(e)}'}), 500

    panorama_id = str(uuid.uuid4())
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(suffix='.jpg', delete=False) as tmp:
            tmp_path = tmp.name
            Image.fromarray(equi).save(tmp_path, 'JPEG', quality=92)

        result = cloudinary.uploader.upload(
            tmp_path,
            folder='lc360/projects/' + uid,
            public_id=panorama_id,
            resource_type='image',
            overwrite=True,
        )
        cloudinary_url = result['secure_url']
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Upload Cloudinary échoué : {str(e)}'}), 500
    finally:
        if tmp_path and os.path.exists(tmp_path):
            os.unlink(tmp_path)

    # Sauvegarder dans Firestore
    try:
        from datetime import datetime, timezone
        now_iso  = datetime.now(timezone.utc).isoformat()
        scene_id = f'scene_{int(datetime.now(timezone.utc).timestamp() * 1000)}'

        new_scene = {
            'id':        scene_id,
            'name':      scene_name,
            'imageUrl':  cloudinary_url,
            'hotspots':  [],
            'createdAt': now_iso,
            'marker':    marker_data,  # Stocker les métadonnées du marker
        }

        if is_update:
            project_doc  = existing_check[0]
            # Vérifier que le document existe vraiment
            project_real = projects_ref.document(project_doc.id).get()
            if not project_real.exists:
                is_update = False

        if is_update:
            project_data = project_real.to_dict()
            scenes       = project_data.get('scenes', [])
            replaced = False
            for i, s in enumerate(scenes):
                if s.get('name', '').strip().lower() == scene_name.strip().lower():
                    scenes[i] = {**s, 'imageUrl': cloudinary_url, 'marker': marker_data}
                    replaced  = True
                    break
            if not replaced:
                scenes.append(new_scene)
            projects_ref.document(project_doc.id).update({
                'scenes':    scenes,
                'updatedAt': firestore.SERVER_TIMESTAMP,
            })
            project_id = project_doc.id
        
        if not is_update:
            project_id = projects_ref.document().id
            projects_ref.document(project_id).set({
                'id':          project_id,
                'name':        project_name,
                'description': '',
                'location':    'sketchup_markers',
                'ownerId':     uid,
                'status':      'draft',
                'scenes':      [new_scene],
                'createdAt':   firestore.SERVER_TIMESTAMP,
                'updatedAt':   firestore.SERVER_TIMESTAMP,
            })

        # Incrémenter compteur exports
        if user_plan != 'pro':
            month_key = datetime.now(timezone.utc).strftime('%Y-%m')
            exports   = user_data.get('exports', {})
            count     = exports.get(month_key, 0)
            db.collection('users').document(uid).update({f'exports.{month_key}': count + 1})

    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Firestore échoué : {str(e)}'}), 500

    return jsonify({
        'status':        'success',
        'panorama_id':   scene_id,
        'project_id':    project_id,
        'cloudinary_url': cloudinary_url,
        'scene_name':    scene_name,
        'project_name':  project_name,
        'user_plan':     user_plan,
    })


@app.route('/api/compute-hotspots', methods=['POST'])
def compute_hotspots():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    try:
        data         = request.get_json()
        project_name = data.get('project_name', '')
        markers      = data.get('markers', [])
        links        = data.get('links', [])

        if not markers or not links:
            return jsonify({'status': 'success', 'hotspots_created': 0})

        # Récupérer le projet dans Firestore
        projects_ref = db.collection('projects')
        existing     = list(projects_ref.where('ownerId', '==', uid).where('name', '==', project_name).limit(1).stream())
        if not existing:
            return jsonify({'status': 'error', 'error': 'Projet non trouvé'}), 404

        project_doc  = existing[0]
        project_data = project_doc.to_dict()
        scenes       = project_data.get('scenes', [])

        # Indexer markers par marker_id — données fraîches de l'extension
        marker_map = {m['marker_id']: m for m in markers}

        # Mettre à jour les métadonnées marker dans les scènes Firestore
        # avec les données fraîches reçues de l'extension
        for i, scene in enumerate(scenes):
            marker_meta = scene.get('marker', {})
            mid = marker_meta.get('marker_id')
            if mid and mid in marker_map:
                scenes[i]['marker'] = marker_map[mid]

        # Indexer scenes par marker_id
        scene_map = {}
        for scene in scenes:
            marker_meta = scene.get('marker', {})
            mid = marker_meta.get('marker_id')
            if mid:
                scene_map[mid] = scene

        print(f"[HOTSPOTS] scene_map keys: {list(scene_map.keys())}", flush=True)
        print(f"[HOTSPOTS] marker_map keys: {list(marker_map.keys())}", flush=True)
        print(f"[HOTSPOTS] links: {links}", flush=True)
        for m in markers:
            print(f"[HOTSPOTS] marker {m['name']} yaw_ref={m.get('yaw_ref',0)}", flush=True)

        hotspots_created = 0

        import math

        def calc_hotspot(from_m, to_m, from_s, to_s):
            """Calcule un hotspot de from_m vers to_m"""
            fp = from_m['position']
            tp = to_m['position']

            dx = tp['x'] - fp['x']
            dy = tp['y'] - fp['y']
            dz = tp['z'] - fp['z']

            dist_h  = (dx**2 + dy**2) ** 0.5
            # Le panorama est capturé aligné sur la flèche du marker
            # donc yaw_ref est déjà intégré dans le panorama — on calcule
            # le yaw absolu puis on soustrait yaw_ref pour obtenir le yaw dans le panorama
            # Calcul en radians — PSV stocke et attend des radians
            yaw_abs_rad = math.atan2(dx, dy)  # 0 = Nord (+Y)
            yaw_ref_rad = math.radians(from_m.get('yaw_ref', 0))
            yaw_rad     = yaw_abs_rad - yaw_ref_rad

            # Pitch vers le sol — pointer vers le sol à la position du marker cible
            # camera_height en mm → convertir en unités SketchUp (pouces)
            camera_height_mm = from_m.get('camera_height', 1600)
            camera_height_in = camera_height_mm / 25.4  # mm → pouces
            # Angle vers le bas = atan(hauteur_camera / distance_horizontale)
            pitch_rad = -math.atan2(camera_height_in, dist_h)

            yaw   = yaw_rad
            pitch = pitch_rad
            print(f"[HOTSPOT] {from_m['name']}→{to_m['name']} yaw_abs={math.degrees(yaw_abs_rad):.1f} yaw_ref={from_m.get('yaw_ref',0):.1f} yaw_final={math.degrees(yaw_rad):.1f}", flush=True)

            # arrivalYaw = direction du déplacement vue depuis to_m
            # = vecteur from→to corrigé avec yaw_ref de to_m
            arr_yaw_rad = math.atan2(dx, dy) - math.radians(to_m.get('yaw_ref', 0))

            return {
                'id':            f'hs_{from_m["marker_id"]}_{to_m["marker_id"]}',
                'type':          'navigation',
                'targetSceneId': to_s['id'],
                'yaw':           round(yaw, 4),
                'pitch':         round(pitch, 4),
                'arrivalYaw':    round(arr_yaw_rad, 4),
                'arrivalPitch':  0,
                'label':         to_m.get('name', 'Aller'),
                'icon':          'arrow',
                'style':         'floor',
                'color':         '#ffffff',
                'size':          2,
            }

        def add_hotspot_to_scene(scenes, scene_id, hotspot):
            for i, scene in enumerate(scenes):
                if scene.get('id') == scene_id:
                    existing = scene.get('hotspots', [])
                    ids      = [h.get('id') for h in existing]
                    if hotspot['id'] not in ids:
                        existing.append(hotspot)
                        scenes[i]['hotspots'] = existing
                        return True
            return False

        # Calculer les hotspots pour chaque lien
        for link in links:
            from_id = link.get('from')
            to_id   = link.get('to')

            from_marker = marker_map.get(from_id)
            to_marker   = marker_map.get(to_id)
            from_scene  = scene_map.get(from_id)
            to_scene    = scene_map.get(to_id)

            if not all([from_marker, to_marker, from_scene, to_scene]):
                continue

            # Hotspot A → B
            hotspot_ab = calc_hotspot(from_marker, to_marker, from_scene, to_scene)
            if add_hotspot_to_scene(scenes, from_scene['id'], hotspot_ab):
                hotspots_created += 1

        # Mettre à jour Firestore
        projects_ref.document(project_doc.id).update({
            'scenes':    scenes,
            'updatedAt': firestore.SERVER_TIMESTAMP,
        })

        print(f"[HOTSPOTS] {hotspots_created} hotspots créés pour projet {project_name}", flush=True)
        return jsonify({
            'status':           'success',
            'hotspots_created': hotspots_created,
        })

    except Exception as e:
        print(f"[HOTSPOTS ERROR] {str(e)}", flush=True)
        return jsonify({'status': 'error', 'error': str(e)}), 500


@app.route('/api/project-scenes', methods=['GET'])
def project_scenes():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    project_name = request.args.get('project_name', '')
    if not project_name:
        return jsonify({'status': 'success', 'scenes': []})

    try:
        existing = list(db.collection('projects')
            .where('ownerId', '==', uid)
            .where('name', '==', project_name)
            .limit(1).stream())

        if not existing:
            return jsonify({'status': 'success', 'scenes': [], 'project_exists': False})

        project_data = existing[0].to_dict()
        scenes = project_data.get('scenes', [])
        scene_names = [s.get('name', '') for s in scenes]

        return jsonify({
            'status':          'success',
            'project_exists':  True,
            'scene_names':     scene_names,
        })
    except Exception as e:
        return jsonify({'status': 'error', 'error': str(e)}), 500


@app.route('/api/upload-floorplan', methods=['POST'])
def upload_floorplan():
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    project_name     = request.form.get('project_name', '')
    marker_positions_raw = request.form.get('marker_positions', '[]')

    try:
        marker_positions = json.loads(marker_positions_raw)
    except:
        marker_positions = []

    f = request.files.get('floorplan')
    if not f:
        return jsonify({'status': 'error', 'error': 'Image plan manquante'}), 400

    # Upload vers Cloudinary
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(suffix='.jpg', delete=False) as tmp:
            tmp_path = tmp.name
            f.save(tmp_path)

        result = cloudinary.uploader.upload(
            tmp_path,
            folder='lc360/floorplans/' + uid,
            public_id=f'floorplan_{project_name.replace(" ", "_")}',
            resource_type='image',
            overwrite=True,
        )
        floorplan_url = result['secure_url']
    except Exception as e:
        return jsonify({'status': 'error', 'error': f'Upload échoué : {str(e)}'}), 500
    finally:
        if tmp_path and os.path.exists(tmp_path):
            os.unlink(tmp_path)

    # Mettre à jour le projet dans Firestore
    try:
        projects_ref = db.collection('projects')
        existing = list(projects_ref.where('ownerId', '==', uid).where('name', '==', project_name).limit(1).stream())

        if not existing:
            return jsonify({'status': 'error', 'error': 'Projet non trouvé'}), 404

        project_doc  = existing[0]
        project_data = project_doc.to_dict()
        scenes       = project_data.get('scenes', [])

        # Indexer les scènes par marker_id pour retrouver les scene_id
        scene_by_marker = {}
        for scene in scenes:
            mid = scene.get('marker', {}).get('marker_id')
            if mid:
                scene_by_marker[mid] = scene.get('id')

        # Construire les hotspots du plan avec scene_id
        plan_hotspots = []
        for mp in marker_positions:
            mid      = mp.get('marker_id')
            scene_id = scene_by_marker.get(mid)
            if scene_id:
                plan_hotspots.append({
                    'marker_id': mid,
                    'name':      mp.get('name', ''),
                    'x':         mp.get('x', 0),
                    'y':         mp.get('y', 0),
                    'scene_id':  scene_id,
                })

        # Stocker le plan dans le projet
        projects_ref.document(project_doc.id).update({
            'floorplan': {
                'url':      floorplan_url,
                'hotspots': plan_hotspots,
            },
            'updatedAt': firestore.SERVER_TIMESTAMP,
        })

        print(f"[FLOORPLAN] Uploaded for project {project_name} with {len(plan_hotspots)} hotspots", flush=True)

        return jsonify({
            'status':          'success',
            'floorplan_url':   floorplan_url,
            'hotspots_count':  len(plan_hotspots),
        })

    except Exception as e:
        return jsonify({'status': 'error', 'error': str(e)}), 500

@app.route('/health', methods=['GET'])
def health():
    return jsonify({'status': 'ok', 'service': 'IZI360 Backend'})

if __name__ == '__main__':
    port = int(os.environ.get('PORT', 8080))
    app.run(host='0.0.0.0', port=port, debug=False)

# ── Stripe Webhook ───────────────────────────────────────────────
import stripe

stripe.api_key = os.environ.get('STRIPE_SECRET_KEY', '')
STRIPE_WEBHOOK_SECRET = os.environ.get('STRIPE_WEBHOOK_SECRET', '')

@app.route('/webhook-stripe', methods=['POST'])
def stripe_webhook():
    payload    = request.get_data()
    sig_header = request.headers.get('Stripe-Signature', '')

    try:
        event = stripe.Webhook.construct_event(
            payload, sig_header, STRIPE_WEBHOOK_SECRET
        )
    except Exception as e:
        return jsonify({'error': str(e)}), 400

    # Abonnement activé
    if event['type'] in ('customer.subscription.created', 'customer.subscription.updated'):
        sub         = event['data']['object']
        customer_id = sub['customer']
        status      = sub['status']

        try:
            customer = stripe.Customer.retrieve(customer_id)
            email    = customer.get('email', '')

            # Chercher le client_reference_id depuis la session Checkout
            client_reference_id = ''
            try:
                sessions = stripe.checkout.Session.list(subscription=sub['id'], limit=1)
                if sessions.data:
                    client_reference_id = sessions.data[0].get('client_reference_id') or ''
            except Exception:
                pass

            print(f"[STRIPE] email={email} client_ref={client_reference_id}", flush=True)

            uid = None
            if client_reference_id:
                uid = client_reference_id
                print(f"[STRIPE] uid from client_reference_id: {uid}", flush=True)
            else:
                users = list(db.collection('users').where('email', '==', email).limit(1).stream())
                if users:
                    uid = users[0].id
                    print(f"[STRIPE] uid from email: {uid}", flush=True)
                else:
                    print(f"[STRIPE] No user found for email={email}", flush=True)

            if uid:
                plan = 'pro' if status == 'active' else 'free'
                db.collection('users').document(uid).update({
                    'plan':             plan,
                    'stripeCustomerId': customer_id,
                    'stripeSubStatus':  status,
                    'planUpdatedAt':    firestore.SERVER_TIMESTAMP,
                })
                print(f"[STRIPE] Updated user {uid} plan={plan}", flush=True)
        except Exception as e:
            print(f"[STRIPE ERROR] {str(e)}", flush=True)

    # Abonnement annulé
    elif event['type'] == 'customer.subscription.deleted':
        sub         = event['data']['object']
        customer_id = sub['customer']
        try:
            customer = stripe.Customer.retrieve(customer_id)
            email    = customer.get('email', '')
            users    = list(db.collection('users').where('email', '==', email).limit(1).stream())
            if users:
                uid = users[0].id
                db.collection('users').document(uid).update({
                    'plan':            'free',
                    'stripeSubStatus': 'canceled',
                    'planUpdatedAt':   firestore.SERVER_TIMESTAMP,
                })
                print(f"[STRIPE] Canceled user {uid}", flush=True)
        except Exception as e:
            print(f"[STRIPE ERROR] {str(e)}", flush=True)

    return jsonify({'status': 'ok'})

@app.route('/api/media-library', methods=['GET'])
def media_library():
    # Vérifier la clé d'activation
    uid, err = verify_token(request)
    if err:
        return jsonify({'status': 'error', 'error': f'Auth: {err}'}), 401

    try:
        # Lister toutes les images de l'utilisateur dans Cloudinary
        results = []
        next_cursor = None

        while True:
            params = {
                'type': 'upload',
                'max_results': 100,
                'prefix': f'lc360/',
            }
            if next_cursor:
                params['next_cursor'] = next_cursor

            response = cloudinary.api.resources(**params)
            
            for r in response.get('resources', []):
                # Inclure toutes les images du dossier lc360
                results.append({
                    'url':        r['secure_url'],
                    'public_id':  r['public_id'],
                    'width':      r.get('width', 0),
                    'height':     r.get('height', 0),
                    'created_at': r.get('created_at', ''),
                    'folder':     r.get('folder', ''),
                })

            next_cursor = response.get('next_cursor')
            if not next_cursor:
                break

        # Trier par date décroissante
        results.sort(key=lambda x: x['created_at'], reverse=True)

        return jsonify({'status': 'success', 'images': results, 'total': len(results)})

    except Exception as e:
        return jsonify({'status': 'error', 'error': str(e)}), 500
