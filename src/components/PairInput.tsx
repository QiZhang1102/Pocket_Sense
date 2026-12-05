import { useEffect, useRef, useState } from "react";

import { frame, readPhoto, type PairFrame } from "../lib/pairFrames";

type TorchState = { torch?: boolean };
async function setTorch(track: MediaStreamTrack, torch: boolean) {
  await track.applyConstraints({
    advanced: [{ torch } as MediaTrackConstraintSet],
  });
  if (
    (track.getSettings() as MediaTrackSettings & TorchState).torch !== torch
  ) {
    throw new Error(
      "The camera did not confirm the light setting. Import the two photos instead.",
    );
  }
}

async function nextExposure(video: HTMLVideoElement) {
  // Wait for fresh decoded frames after switching the continuous LED.
  const start = video.currentTime;
  const deadline = performance.now() + 3500;
  while (video.readyState < 2 || video.currentTime - start < 0.35) {
    if (performance.now() > deadline)
      throw new Error("The camera preview stopped updating.");
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  return frame(video, video.videoWidth, video.videoHeight);
}

export function PairInput({
  onPair,
}: {
  onPair: (base: PairFrame, lit: PairFrame, name: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [camera, setCamera] = useState(false);
  const [error, setError] = useState("");
  const baseFile = useRef<HTMLInputElement>(null);
  const litFile = useRef<HTMLInputElement>(null);
  const video = useRef<HTMLVideoElement>(null);
  const stream = useRef<MediaStream | null>(null);
  const generation = useRef(0);
  function release() {
    stream.current?.getTracks().forEach((track) => track.stop());
    stream.current = null;
  }
  useEffect(
    () => () => {
      generation.current++;
      release();
    },
    [],
  );
  function close() {
    generation.current++;
    release();
    setCamera(false);
    setOpen(false);
    setBusy(false);
    setError("");
  }
  async function run(action: (token: number) => Promise<void>) {
    const token = ++generation.current;
    setBusy(true);
    setError("");
    try {
      await action(token);
    } catch (err) {
      if (token === generation.current) {
        release();
        setCamera(false);
        setError(
          err instanceof Error ? err.message : "Could not open the pair.",
        );
      }
    } finally {
      if (token === generation.current) setBusy(false);
    }
  }
  function install(base: PairFrame, lit: PairFrame, name: string) {
    if (base.width !== lit.width || base.height !== lit.height) {
      throw new Error(
        "Choose two photos with the same dimensions, orientation and framing.",
      );
    }
    release();
    onPair(base, lit, name);
    close();
  }
  async function openCamera(token: number) {
    if (!navigator.mediaDevices?.getUserMedia)
      throw new Error("Camera access is unavailable. Import two photos below.");
    const media = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: { facingMode: { ideal: "environment" } },
    });
    if (token !== generation.current) {
      media.getTracks().forEach((track) => track.stop());
      return;
    }
    stream.current = media;
    const track = media.getVideoTracks()[0];
    const capability = (
      track?.getCapabilities?.() as { torch?: boolean | boolean[] } | undefined
    )?.torch;
    if (
      capability !== true &&
      !(Array.isArray(capability) && capability.includes(true))
    ) {
      throw new Error(
        "This camera does not expose light control. Import an unlit and a lit photo below.",
      );
    }
    await setTorch(track, false);
    if (token !== generation.current || !video.current) return;
    video.current.srcObject = media;
    await video.current.play();
    if (token === generation.current) setCamera(true);
  }
  async function capturePair(token: number) {
    const track = stream.current!.getVideoTracks()[0];
    const preview = video.current!;
    await setTorch(track, false);
    if (token !== generation.current) return;
    const base = await nextExposure(preview);
    if (token !== generation.current) return;
    await setTorch(track, true);
    if (token !== generation.current) return;
    const lit = await nextExposure(preview);
    if (token !== generation.current) return;
    await setTorch(track, false);
    if (token === generation.current)
      install(base, lit, "Camera pair · light on");
  }
  async function importPair(token: number) {
    const basePhoto = baseFile.current?.files?.[0],
      litPhoto = litFile.current?.files?.[0];
    if (!basePhoto || !litPhoto)
      throw new Error("Choose both the reference and measurement photos.");
    const base = await readPhoto(basePhoto);
    if (token !== generation.current) return;
    const lit = await readPhoto(litPhoto);
    if (token === generation.current) install(base, lit, litPhoto.name);
  }
  return (
    <div className="pair-input">
      <button
        type="button"
        className="iw-text-button"
        aria-expanded={open}
        onClick={() => (open ? close() : setOpen(true))}
      >
        {open ? "Close photo pair" : "Use a photo pair"}
      </button>
      {open && (
        <div className="pair-options">
          <p>
            Keep the scene still. Use the light-off frame as the reference and
            select the object in the lit frame.
          </p>
          <video
            ref={video}
            muted
            playsInline
            hidden={!camera}
            aria-label="Pair camera preview"
          />
          <button
            className="button subtle compact"
            disabled={busy}
            onClick={() => void run(camera ? capturePair : openCamera)}
          >
            {camera ? "Capture off / on pair" : "Open pair camera"}
          </button>
          <label>
            Reference photo · light off
            <input
              ref={baseFile}
              type="file"
              accept="image/jpeg,image/png,image/webp"
              disabled={busy}
            />
          </label>
          <label>
            Measurement photo · light on
            <input
              ref={litFile}
              type="file"
              accept="image/jpeg,image/png,image/webp"
              disabled={busy}
            />
          </label>
          <button
            className="button subtle compact"
            disabled={busy}
            onClick={() => void run(importPair)}
          >
            Analyze photo pair
          </button>
          {busy && <p role="status">Preparing the pair…</p>}
          {error && <p role="alert">{error}</p>}
        </div>
      )}
    </div>
  );
}
