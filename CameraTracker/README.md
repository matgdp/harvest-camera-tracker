# Harvest Camera Tracker

Automatic person tracking and PTZ camera control for Harvest Community Church livestreams. The standalone app uses Apple Vision to follow a person, RTSP for the camera preview, and VISCA over TCP to move a PTZOptics camera. It tracks on one selected camera at a time and runs independently of ATEM and NDI.

## Download for Intel Mac

The current build requires an **Intel Mac running macOS 14 or later**. The download is an Intel-only, ad hoc signed test build.

1. Sign in to GitHub and open the [Intel build](https://github.com/matgdp/harvest-camera-tracker/actions/runs/49139187477).
2. Under **Artifacts**, download **Camera-Tracker-Intel** and extract the ZIP. If it contains another ZIP, extract that too. The current app bundle is named `Camera Tracker.app`.

## Set up and track

1. Install FFmpeg with `brew install ffmpeg` if Homebrew is installed. The app
   checks `/usr/local/bin/ffmpeg` and `/opt/homebrew/bin/ffmpeg`.
2. In the **Cameras** menu, choose **Add Camera**, enter the camera name and
   address, then save it. The app starts VISCA and RTSP when you save or switch
   cameras, and reconnects to the last selected camera on launch. When the
   window is narrow, select the current camera name to switch cameras. Use
   **Cameras → Reorder** to change the camera order. VISCA TCP
   defaults to port `5678`. RTSP defaults to port `554` and path `/2` on many
   PTZOptics models. Check your camera's web UI for its stream path. If RTSP
   cannot start, the app retries automatically. **Retry Video** is available
   when those attempts have ended. Use **Cameras → Reconnect** to restart VISCA
   and RTSP together.
3. Click a person in the video or select **Start Tracking** to acquire the person
   nearest the center. The control shows **Acquiring**, **Tracking**, or
   **Searching**. The camera pans to keep the subject horizontally centered and
   ramps up speed when the subject moves quickly toward the edge. Changing
   **Framing** adjusts zoom and tilt when the subject's size can be measured.
   **Auto zoom** controls whether the
   app maintains that size as the subject moves.
   Turn off **Move camera** to test tracking with the video and tracking box alone.
   Auto zoom starts off. Hold an arrow key to pan or tilt manually and release it
   to stop. Manual movement takes over from tracking. **Stop** or Escape stops
   tracking and manual motion.
4. The app uses visible head and shoulder landmarks to keep a nearby subject
   matched when foreground objects obscure the lower body. It takes additional
   appearance samples every few seconds when it has a confident match. **Capture reference** pins a sample until you replace it or
   stop tracking. If the subject disappears, the camera holds the shot and the
   app keeps looking for a clear match. Click someone in the video to switch
   subjects. Appearance samples stay in memory for the tracking session.

## Camera diagnostics

Open the waveform button beside the camera controls to see VISCA, RTSP, and
tracking events in a separate window. Connection events are logged with tracking off. **Copy Log** copies the latest 200 events. The log stays in
memory and contains no video or camera addresses. The preview delay defaults to
0.45 seconds. Adjust the estimate if your camera feed runs noticeably behind
that. The tracker uses the preview alone when camera position feedback is absent
or stale.

## Build from source

On macOS with Swift and the Xcode command-line tools, run `swift test` and
`./build.sh` in this directory. The bundle will be in `dist/Camera Tracker.app`.

## Credits

Camera control, framing, and subject matching were adapted from Churchfront
Video, Copyright 2026 Churchfront LLC. See LICENSE and NOTICE.
