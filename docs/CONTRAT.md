# Contrat d’interface — v1

> Source de vérité partagée par l'API, le worker, la plateforme et la CI. Toute modification
> ultérieure passe par une PR relue par les rôles concernés.
>
> Validé par : API ☑ · Worker ☑ · Plateforme ☑ · CI & Ops ☑

| Élément | Valeur |
|---|---|
| Endpoint interne | `http://floci:4566`, `us-east-1` |
| S3 | bucket `uploads`, clé `<job_id>/<nom_nettoyé>` |
| SQS | `jobs`, visibilité 120 s, long polling 10 s |
| DLQ | `jobs-dlq`, `maxReceiveCount=3` |
| DynamoDB | `results`, clé de partition `job_id` (`S`), `PAY_PER_REQUEST` |

## Message SQS

```json
{"job_id":"<uuid>","bucket":"uploads","key":"<uuid>/rapport.txt","submitted_at":"2026-12-18T09:00:00+00:00"}
```

Les trois premiers champs sont des chaînes non vides et obligatoires ; `submitted_at` est l’horodatage UTC fourni par l’API.

## États et données

- `PENDING` : `job_id`, `status`, `filename`, `submitted_at`. Écrit après la conservation S3 et avant la publication.
- `DONE` : données précédentes, plus `processed_at`, `lines`, `words`, `bytes` et `sha256`.
- `FAILED` : objet S3 absent signalé comme erreur définitive, `processed_at` et `error` ; accusé après l’écriture.
- JSON invalide ou message incomplet : pas d’accusé ; la politique SQS déplace le message en DLQ. Une DLQ ne change pas DynamoDB automatiquement. Hors erreur définitive identifiée, un job peut rester `PENDING` : la réconciliation automatique n’est pas incluse.
- `lines` repose sur `str.splitlines()`, `words` sur `str.split()` après décodage UTF-8 avec remplacement. `bytes` et `sha256` portent sur les octets originaux. Pas d’extraction PDF/DOCX.
- L’écriture conditionnelle du premier état terminal évite qu’une livraison tardive ne le remplace.

## HTTP

| Route | Contrat |
|---|---|
| `POST /upload` | multipart `file` ; `202 {job_id}` ; `400` si absent ; `413` si requête > 10 Mio ; `503` si dépendance indisponible |
| `GET /status/<job_id>` | `200` item, `404` inconnu, `503` base indisponible |
| `GET /healthz` | `200 {status:"ok", version}` si bucket, queue et table joignables ; sinon `503` |
| `GET /metrics` | métriques Prometheus |

Le code ne retourne pas de reçu si AWS n’a pas confirmé le chemin d’acceptation. Les trois opérations ne sont pas transactionnelles : une erreur peut laisser un objet ou une fiche à réconcilier.

## Métriques, paramètres et secrets

| Composant | Métriques |
|---|---|
| API `:8000/metrics` | `uploads_total`, `http_requests_total{route,code}` (hors santé et métriques), `upload_bytes` |
| Worker `:9100/metrics` | `jobs_processed_total`, `jobs_failed_total` (tentatives), `job_processing_seconds` |

Variables : `AWS_ENDPOINT_URL`, `AWS_DEFAULT_REGION`, `BUCKET_NAME`, `QUEUE_NAME`, `TABLE_NAME`, `APP_VERSION` (API), `METRICS_PORT` (worker), `SECRETS_DIR` (`/run/secrets` par défaut).

En Swarm, `aws_access_key_id` et `aws_secret_access_key` sont montés comme secrets. En Compose, repli sur `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` avec les identifiants factices de Floci.
