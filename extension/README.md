# IZI360 — Extension SketchUp + Backend Cloud Run

## Structure du projet

```
IZI360/
├── extension/
│   ├── izi360_cubemap.rb          ← Point d'entrée SketchUp
│   └── izi360_cubemap/
│       └── main.rb                ← Module principal
└── backend/
    ├── main.py                    ← Flask API
    ├── requirements.txt
    └── Dockerfile
```

---

## 1. Configuration de l'extension Ruby

Ouvrez `extension/izi360_cubemap/main.rb` et remplacez :

```ruby
FIREBASE_API_KEY  = 'VOTRE_FIREBASE_WEB_API_KEY'
BACKEND_URL       = 'https://votre-backend.run.app'
```

- **FIREBASE_API_KEY** : trouvez-la dans Firebase Console → Paramètres du projet → Clé API Web
- **BACKEND_URL** : l'URL de votre service Cloud Run (après déploiement)

---

## 2. Packaging de l'extension (.rbz)

```bash
cd extension/
zip -r ../izi360_cubemap.rbz izi360_cubemap.rb izi360_cubemap/
```

Le fichier `izi360_cubemap.rbz` est prêt à installer.

---

## 3. Installation dans SketchUp

1. Ouvrez SketchUp
2. Extensions → Gestionnaire d'extensions → Installer l'extension
3. Sélectionnez `izi360_cubemap.rbz`
4. Redémarrez SketchUp
5. L'extension apparaît dans Extensions → **IZI360 — Exporter en 360°**

---

## 4. Déploiement du backend sur Cloud Run

### Prérequis
- Google Cloud CLI installé
- Projet Firebase configuré avec Firestore

### Créer le service account Firebase Admin
```bash
# Dans Google Cloud Console → IAM → Service Accounts
# Créer un compte avec les rôles : Firebase Admin SDK, Cloud Datastore User
# Télécharger la clé JSON
```

### Déployer sur Cloud Run
```bash
cd backend/

# Build et push
gcloud builds submit --tag gcr.io/VOTRE_PROJECT_ID/izi360-backend

# Déployer
gcloud run deploy izi360-backend \
  --image gcr.io/VOTRE_PROJECT_ID/izi360-backend \
  --platform managed \
  --region europe-west1 \
  --allow-unauthenticated \
  --set-env-vars CLOUDINARY_CLOUD_NAME=votre_cloud_name \
  --set-env-vars CLOUDINARY_API_KEY=votre_api_key \
  --set-env-vars CLOUDINARY_API_SECRET=votre_api_secret \
  --set-env-vars FIREBASE_PROJECT_ID=votre_project_id \
  --service-account votre-service-account@votre-project.iam.gserviceaccount.com
```

L'URL du service sera affichée après déploiement — copiez-la dans `BACKEND_URL` de l'extension Ruby.

---

## 5. Variables d'environnement Cloud Run

| Variable | Description |
|---|---|
| `CLOUDINARY_CLOUD_NAME` | Nom du cloud Cloudinary (ex: `dqbub7scb`) |
| `CLOUDINARY_API_KEY` | Clé API Cloudinary |
| `CLOUDINARY_API_SECRET` | Secret API Cloudinary |
| `FIREBASE_PROJECT_ID` | ID du projet Firebase (ex: `lc360-5d3e9`) |

---

## 6. Flux utilisateur

1. Ouvrir SketchUp avec un modèle comportant des **scènes** (onglets)
2. Extensions → **IZI360 — Exporter en 360°**
3. Saisir email + mot de passe IZI360 (mémorisé pour 1h)
4. Saisir le nom du projet
5. Cocher les scènes à exporter (`oui`/`non`)
6. Confirmer → export automatique
7. Retrouver la visite dans son compte IZI360

---

## 7. Règles Firestore à ajouter

```
match /users/{userId}/panoramas/{panoramaId} {
  allow read, write: if request.auth.uid == userId;
}
```

---

## Notes techniques

- **Résolution** : 2048×2048 px par face → panorama final 4096×2048 px
- **Temps estimé** : ~30s par scène (capture + stitch + upload)
- **Format sortie** : JPEG qualité 92%, équirectangulaire
- **Token Firebase** : valide 1h, mémorisé dans les préférences SketchUp
- **Compatible** : SketchUp 2021+ (Ruby 2.7)
