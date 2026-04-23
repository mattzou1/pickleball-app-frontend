# Pickleball Kitchen Fault Detector — iOS App


## Project overview

Native iOS app (Swift / SwiftUI) that lets a user record or upload a pickleball game, calibrate the court, run kitchen (non-volley zone) foot-fault detection on the backend, and review the detected faults. The heavy CV pipeline (pose tracking, ball detection, fault correlation) runs server-side — the app is a thin client for capture, calibration UI, job polling, and review.

The backend lives in a separate repository (`pickleball-app`, Python). This iOS app never runs CV models locally.

## Architecture

```
iOS App (this repo)                 Backend API (separate repo)
──────────────────                  ───────────────────────────
 Capture / Picker    ──upload──►    POST /videos
 Calibration UI     ──6 points──►   POST /videos/{id}/calibration
 Start Detection    ──────────►     POST /videos/{id}/detect  (async job)
 Job Status          ◄──poll──      GET  /jobs/{id}
 Review UI           ◄──faults──    GET  /videos/{id}/faults
 Accept/Reject      ──────────►     PATCH /faults/{id}
```

Primary screens:
- **Library** — list of uploaded videos with status (uploaded, calibrated, processing, reviewed)
- **Calibration** — displays a frame, user taps 6 points (4 kitchen corners + 2 net top corners, in that order)
- **Processing** — progress indicator while detection job runs
- **Review** — swipe through detected faults, accept or reject each, with inline clip playback

## Backend API

Base URL: configured per build (dev / staging / prod) via `.xcconfig`. All requests are JSON unless noted. Auth is via `Authorization: Bearer <token>` once auth lands; treat as a required header in all networking code.

### Conventions

- All IDs are UUID strings.
- All timestamps are ISO-8601 UTC.
- All pixel coordinates are `[x, y]` arrays of floats, in the **original input resolution** of the uploaded video. The backend stores `input_resolution: [w, h]` and verifies it at detect time; the iOS app must send pixel coordinates in that same space (not the scaled-down display size used during calibration UI).
- Errors return `{ "error": { "code": "...", "message": "..." } }` with appropriate HTTP status.

### Endpoints

#### `POST /videos`
Upload a video file. `multipart/form-data` with field `file` (MP4).

Response:
```json
{
  "id": "uuid",
  "filename": "match.mp4",
  "duration_seconds": 312.4,
  "input_resolution": [1920, 1080],
  "fps": 30.0,
  "status": "uploaded",
  "created_at": "2026-04-23T12:00:00Z"
}
```

#### `GET /videos`
List the user's videos. Supports `?status=uploaded|calibrated|processing|ready|reviewed` and pagination via `?cursor=...&limit=...`.

#### `GET /videos/{id}`
Single video metadata, including latest `calibration_id` and `job_id` if present.

#### `GET /videos/{id}/frame?t={seconds}`
Returns a JPEG of the frame at time `t`. Used as the backdrop for the calibration tap UI. Response is `image/jpeg`; the frame is at full input resolution — the app must scale for display and scale tapped points back before submitting.

#### `POST /videos/{id}/calibration`
Submit the 6 calibration points. Order matters: 4 kitchen polygon corners (convex quad enclosing both kitchens), then 2 net top corners (left, right).

Request:
```json
{
  "kitchen_polygon": [[x1, y1], [x2, y2], [x3, y3], [x4, y4]],
  "net_left_pixel": [x, y],
  "net_right_pixel": [x, y],
  "input_resolution": [1920, 1080]
}
```

Response mirrors the stored calibration JSON (schema_version 3) plus an `id`. The backend validates that `input_resolution` matches the video; mismatch returns 400.

#### `POST /videos/{id}/detect`
Kick off detection. This is an async job — returns immediately with a `job_id`.

Request (all optional, server defaults apply):
```json
{
  "pose_backend": "wholebody",
  "wholebody_mode": "balanced",
  "imgsz": 640,
  "ball_stride": 2,
  "half": null
}
```

Response:
```json
{ "job_id": "uuid", "status": "queued" }
```

#### `GET /jobs/{id}`
Poll job status. The app should poll at ~2–5s intervals while visible, back off when backgrounded.

Response:
```json
{
  "id": "uuid",
  "video_id": "uuid",
  "status": "queued|running|succeeded|failed",
  "progress": 0.42,
  "stage": "pose|ball|correlate",
  "error": null,
  "started_at": "...",
  "finished_at": null
}
```

#### `GET /videos/{id}/faults`
Returns all detected faults for a video. This is the **single source of truth** across the pipeline — the same JSON structure the Python `review.py` consumes.

Response:
```json
{
  "video_id": "uuid",
  "fallback_mode": false,
  "faults": [
    {
      "id": "uuid",
      "frame": 1423,
      "timestamp_seconds": 47.43,
      "player_track_id": 2,
      "side": "left",
      "tier": "HIGH_CONFIDENCE|REVIEW_NEEDED|FILTERED",
      "confidence": 0.87,
      "foot_points": [[x, y], ...],
      "ball_state": "BOUNCED|IN_AIR|UNKNOWN",
      "review_decision": null
    }
  ]
}
```

Tiers: `HIGH_CONFIDENCE` (show prominently), `REVIEW_NEEDED` (requires user decision — this is the default screen), `FILTERED` (hidden by default, accessible via a toggle). When the backend runs in fallback mode (no ball model or detection rate < 40%), all kitchen entries land in `REVIEW_NEEDED` — surface a banner explaining ball tracking was unavailable.

#### `PATCH /faults/{id}`
Update a review decision.

Request:
```json
{ "review_decision": "accepted|rejected" }
```

Response: the updated fault object. The backend writes atomically with an mtime guard — concurrent edits from multiple clients return 409; refetch the list on conflict.

#### `GET /faults/{id}/clip`
Returns a short MP4 clip (a few seconds around the fault frame) for review playback. `video/mp4`. Cache aggressively by fault `id` — clips are immutable once the fault exists.

## iOS-specific guidance

### Networking
- Use `URLSession` with a single shared `APIClient` actor. All endpoints are typed — define `Codable` structs that mirror the JSON above exactly; do not use `[String: Any]`.
- Uploads use `URLSession` background configuration so large videos survive app backgrounding.
- Job polling uses an `AsyncStream` driven by a `Task` that the view cancels on disappear.

### Calibration UI coordinate handling
The image is displayed scaled-down; taps happen in view coordinates. Convert to input-resolution pixels before POSTing. Keep the scale factor derived from `input_resolution` returned by `POST /videos`, not from the displayed `UIImage.size`.

### State model
A `Video` has a derived status from server fields:
- `uploaded` — no calibration yet
- `calibrated` — has calibration, no job run
- `processing` — job `queued` or `running`
- `ready` — job `succeeded`, faults available, no reviews yet
- `reviewed` — every `REVIEW_NEEDED` fault has a non-null `review_decision`
- `failed` — job `failed`

Compute this client-side; the server does not expose a single combined status.

### Review screen behavior
- Default filter: show `HIGH_CONFIDENCE` + `REVIEW_NEEDED`; hide `FILTERED`.
- Tapping accept/reject PATCHes immediately — no "save" button. On failure, revert local state and toast.
- Clip playback autoplays, loops, and mutes by default.

## Code conventions

- **Swift 5.9+ / iOS 17+**. SwiftUI for all new screens; UIKit only where SwiftUI is insufficient (e.g., custom gesture handling on the calibration canvas).
- **Structured concurrency** (`async/await`, `Task`, actors) — no completion handlers in new code.
- **One `APIClient` actor** owns all networking. Views call a view-model; view-models call the client. Views never construct `URLRequest` directly.
- **Feature folders**, not type folders: `Features/Calibration/`, `Features/Review/`, each with its view, view-model, and feature-local models.
- **Dependency injection** via environment for testability; no singletons other than `APIClient.shared` in previews.
- **Tests** with Swift Testing (`@Test`) against a mocked `APIClient` protocol. No live network in unit tests.
- Do not embed the API base URL in source — it comes from `.xcconfig` per build configuration.

## Out of scope (handled by backend)

Do not attempt to port any of this to the device:
- Pose detection, ball detection, bounce detection, fault correlation
- Court calibration math (the iOS app only collects the 6 taps — the backend stores and uses them)
- Video frame extraction (use `GET /videos/{id}/frame` instead of `AVAssetImageGenerator` for calibration, so calibration operates on the exact frame the backend will use)

## Dependencies

Keep the dependency list minimal:
- No third-party networking library — `URLSession` is sufficient.
- No third-party video player — `AVKit` / `VideoPlayer`.
- Consider `swift-collections` only if a measured need arises.
