"use client";
import { useEffect, useState } from "react";
import { getJson, postJson } from "@/lib/account/client";

type Factor = { id: string; status: string };
export function AdminEntry() {
  const [factors, setFactors] = useState<Factor[]>([]);
  const [loadingFactors, setLoadingFactors] = useState(true);
  const [factorId, setFactorId] = useState("");
  const [challengeId, setChallengeId] = useState("");
  const [secret, setSecret] = useState("");
  const [code, setCode] = useState("");
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let active = true;
    void getJson("/account/api/admin/mfa/factors")
      .then((r) => {
        if (!active) return;
        if (r.status === 200 && Array.isArray(r.data.factors)) setFactors(r.data.factors as Factor[]);
        else setError("Could not load your authenticator factors. Reload this page and try again.");
      })
      .catch(() => { if (active) setError("Could not load your authenticator factors. Reload this page and try again."); })
      .finally(() => { if (active) setLoadingFactors(false); });
    return () => { active = false; };
  }, []);

  const enroll = async () => {
    setBusy(true); setNotice(""); setError("");
    try {
      const r = await postJson("/account/api/admin/mfa/enroll", {});
      if (r.status !== 200 || typeof r.data.factorId !== "string" || typeof r.data.secret !== "string") {
        setError("TOTP enrollment failed. Try again, or reload this page if the problem continues."); return;
      }
      setFactorId(r.data.factorId); setSecret(r.data.secret);
      setNotice("Add this setup secret to your authenticator, then start verification below.");
    } catch { setError("TOTP enrollment is unavailable. Try again."); }
    finally { setBusy(false); }
  };

  const challenge = async () => {
    setBusy(true); setNotice(""); setError(""); setChallengeId(""); setCode("");
    try {
      const id = factorId || factors.find((f) => f.status === "verified")?.id;
      if (!id) { setError("Enroll a TOTP factor first, then try again."); return; }
      const r = await postJson("/account/api/admin/mfa/challenge", { factorId: id });
      if (r.status !== 200 || typeof r.data.challengeId !== "string") {
        setError("Could not start TOTP verification. Use the button to try again."); return;
      }
      setFactorId(id); setChallengeId(r.data.challengeId);
      setNotice("Challenge ready. Generate a fresh six-digit code in your authenticator and enter it below.");
    } catch { setError("Could not start TOTP verification. Use the button to try again."); }
    finally { setBusy(false); }
  };

  const verify = async () => {
    setBusy(true); setNotice(""); setError("");
    try {
      const v = await postJson("/account/api/admin/mfa/verify", { factorId, challengeId, code });
      setCode("");
      if (v.status !== 200) { setError("TOTP verification failed. Enter a fresh code, or request a new challenge and try again."); return; }
      setSecret("");
      const start = await postJson("/account/api/admin/handoff/start", {});
      if (start.status !== 200 || typeof start.data.token !== "string") {
        setChallengeId(""); setError("Admin entry is not authorized by the active policy. Request a new challenge to retry."); return;
      }
      const done = await postJson("/account/api/admin/handoff/complete", { token: start.data.token }, { retryCsrf: false });
      if (done.status === 200) window.location.assign("/admin");
      else { setChallengeId(""); setError("Admin handoff expired or was denied. Request a new challenge and try again."); }
    } catch { setChallengeId(""); setError("Verification is unavailable. Request a new challenge and try again."); }
    finally { setBusy(false); }
  };

  return <section className="panel space-y-4 p-6" aria-label="Admin authentication">
    <h2 className="panel-title text-xl">Admin authentication</h2>
    <p className="text-sm text-mist">Local development only. A verified factor and active staff policy are required for entry.</p>
    {!loadingFactors && factors.every((f) => f.status !== "verified") && <div className="space-y-2">
      <p className="text-sm">Set up an authenticator before starting verification.</p>
      <button type="button" className="btn-ghost" disabled={busy} onClick={() => void enroll()}>Enroll TOTP</button>
    </div>}
    {secret && <p className="text-sm">Authenticator setup secret: <code>{secret}</code></p>}
    <div className="space-y-3 border-t border-ink-700 pt-4">
      <h3 className="font-semibold text-parchment">1. Start verification</h3>
      <p className="text-sm text-mist">Request a TOTP challenge before entering a code.</p>
      <button type="button" className="btn-primary" disabled={busy || loadingFactors || (!factorId && factors.every((f) => f.status !== "verified"))}
        onClick={() => void challenge()}>Request TOTP challenge</button>
    </div>
    {challengeId && <div className="space-y-3 border-t border-ink-700 pt-4">
      <h3 className="font-semibold text-parchment">2. Enter a fresh code</h3>
      <p id="admin-totp-hint" className="text-sm text-mist">After requesting the challenge, generate a fresh six-digit code in your authenticator and enter it here. A used or expired code will be refused.</p>
      <label htmlFor="admin-totp" className="block text-sm font-medium text-parchment">Six-digit code</label>
      <input id="admin-totp" className="field w-full max-w-48" type="text" inputMode="numeric" autoComplete="one-time-code" maxLength={6}
        aria-describedby="admin-totp-hint" autoFocus value={code} onChange={(e) => setCode(e.target.value.replace(/\D/g, "").slice(0, 6))} />
      <div><button type="button" className="btn-primary" disabled={busy || code.length !== 6} onClick={() => void verify()}>Verify and enter Admin</button></div>
    </div>}
    {notice && <p role="status" className="text-sm text-conf-high">{notice}</p>}
    {error && <p role="alert" className="text-sm text-danger">{error}</p>}
  </section>;
}
