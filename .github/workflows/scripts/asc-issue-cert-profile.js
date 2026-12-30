// App Store Connect cert + provisioning-profile issuance.
//
// Extracted verbatim from .github/workflows/pub-testflight-ios.yml so both
// the Tauri pipeline and the Zig pipeline share the same signing dance.
// Environment variables are the contract (see the workflow's "Prepare Apple
// distribution signing assets" step):
//
//   ASC_KEY_PATH       — path to AuthKey_<KEY_ID>.p8
//   ASC_ISSUER_ID      — App Store Connect issuer ID
//   ASC_KEY_ID         — App Store Connect key ID
//   APP_BUNDLE_ID      — bundle identifier (com.slowclaw.app)
//   CERT_CSR_PATH      — input CSR (openssl-generated)
//   CERT_OUT_PATH      — output: distribution.cer (base64-decoded)
//   PROFILE_OUT_PATH   — output: profile.mobileprovision (base64-decoded)
//   PROFILE_ID_OUT_PATH   — output: profile UUID
//   PROFILE_NAME_OUT_PATH — output: profile name
//   PROFILE_NAME       — desired profile name
//   SHARE_BUNDLE_ID, SHARE_PROFILE_NAME, SHARE_PROFILE_OUT_PATH, SHARE_PROFILE_ID_OUT_PATH
//                      — the same for the share extension, signed with the same certificate
//   APP_GROUP          — App Group both profiles must carry. Apple's API cannot assign it; that is
//                        done once by hand under Identifiers at developer.apple.com

const crypto = require("crypto");
const fs = require("fs");
const https = require("https");

function base64Url(input) {
  return Buffer.from(input).toString("base64").replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function jwt() {
  const header = { alg: "ES256", kid: process.env.ASC_KEY_ID, typ: "JWT" };
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    iss: process.env.ASC_ISSUER_ID,
    iat: now,
    exp: now + 900,
    aud: "appstoreconnect-v1"
  };
  const body = `${base64Url(JSON.stringify(header))}.${base64Url(JSON.stringify(payload))}`;
  const privateKey = fs.readFileSync(process.env.ASC_KEY_PATH, "utf8");
  const signature = crypto.sign("sha256", Buffer.from(body), {
    key: privateKey,
    dsaEncoding: "ieee-p1363"
  });
  return `${body}.${base64Url(signature)}`;
}

async function request(token, method, path, body) {
  const payload = body ? JSON.stringify(body) : undefined;
  const response = await new Promise((resolve, reject) => {
    const req = https.request({
      hostname: "api.appstoreconnect.apple.com",
      method,
      path,
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: "application/json",
        "Content-Type": "application/json",
        ...(payload ? { "Content-Length": Buffer.byteLength(payload) } : {})
      }
    }, (res) => {
      let raw = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => raw += chunk);
      res.on("end", () => resolve({ status: res.statusCode, raw }));
    });
    req.on("error", reject);
    if (payload) req.write(payload);
    req.end();
  });
  let parsed = {};
  if (response.raw.trim()) {
    parsed = JSON.parse(response.raw);
  }
  if (response.status < 200 || response.status >= 300) {
    const detail = parsed?.errors?.[0]?.detail || parsed?.errors?.[0]?.title || `HTTP ${response.status}`;
    // Include the operation, never tokens, request bodies, or resource IDs.
    const resource = path.split("?")[0].replace(/\/([A-Z0-9]{8,})(?=\/|$)/g, "/<id>");
    throw new Error(`${method} ${resource} (HTTP ${response.status}): ${detail}`);
  }
  return parsed;
}

(async () => {
  const token = jwt();
  const statePath = process.env.SIGNING_STATE_PATH;
  if (process.env.SIGNING_CLEANUP === "1") {
    if (!statePath || !fs.existsSync(statePath)) return;
    const owned = JSON.parse(fs.readFileSync(statePath, "utf8"));
    if (owned.certificate) await request(token, "DELETE", `/v1/certificates/${owned.certificate}`);
    if (owned.shareProfile) await request(token, "DELETE", `/v1/profiles/${owned.shareProfile}`);
    if (owned.profile) await request(token, "DELETE", `/v1/profiles/${owned.profile}`);
    fs.unlinkSync(statePath);
    console.log("Released this run's temporary signing certificate and profile.");
    return;
  }
  const bundleId = process.env.APP_BUNDLE_ID;
  // Apple Distribution is the current certificate for App Store/TestFlight.
  const certificateType = "DISTRIBUTION";
  const bundle = await request(token, "GET", `/v1/bundleIds?filter[identifier]=${encodeURIComponent(bundleId)}`);
  const bundleRecord = bundle.data?.[0];
  if (!bundleRecord?.id) {
    throw new Error(`Bundle ID ${bundleId} was not found in App Store Connect.`);
  }

  if (process.env.SIGNING_PREFLIGHT === "1") {
    console.log("App Store Connect membership and bundle access verified. No signing assets changed.");
    return;
  }

  const shareId = process.env.SHARE_BUNDLE_ID;
  const shareRecord = (await request(token, "GET", `/v1/bundleIds?filter[identifier]=${encodeURIComponent(shareId)}`))
    .data?.find((item) => item.attributes?.identifier === shareId);
  if (!shareRecord) throw new Error(`Bundle ID ${shareId} was not found in App Store Connect.`);

  // Recover prior SlowClaw CI assets. Keep the newest previous certificate
  // alive while Apple processes the current upload. Revoking the certificate
  // immediately after altool returns success makes App Store processing reject
  // the binary with ITMS-90721. Ownership remains constrained by both the CI
  // profile name and bundle relation.
  const old = await request(token, "GET", "/v1/profiles?filter[profileType]=IOS_APP_STORE&limit=200");
  const ownedProfiles = [];
  for (const profile of old.data || []) {
    if (!/^SlowClaw CI App Store \d+-\d+$/.test(profile.attributes?.name || "")) continue;
    const owner = await request(token, "GET", `/v1/profiles/${profile.id}/bundleId`);
    if (owner.data?.id !== bundleRecord.id) continue;
    const certs = await request(token, "GET", `/v1/profiles/${profile.id}/certificates?limit=20`);
    ownedProfiles.push({ profile, certificates: certs.data || [] });
  }
  ownedProfiles.sort((left, right) =>
    Date.parse(right.profile.attributes?.createdDate || 0) -
    Date.parse(left.profile.attributes?.createdDate || 0)
  );
  const retentionMinutes = Number(process.env.SIGNING_RETENTION_MINUTES || "30");
  if (!Number.isFinite(retentionMinutes) || retentionMinutes < 0) {
    throw new Error("SIGNING_RETENTION_MINUTES must be a non-negative number.");
  }
  const retentionMs = retentionMinutes * 60 * 1000;
  for (const [index, owned] of ownedProfiles.entries()) {
    const createdAt = Date.parse(owned.profile.attributes?.createdDate || "");
    const insideGracePeriod = Number.isFinite(createdAt) && Date.now() - createdAt < retentionMs;
    if (index === 0 && (!Number.isFinite(createdAt) || insideGracePeriod)) {
      console.log(`Retaining the newest prior SlowClaw CI signing assets for the ${retentionMinutes}-minute Apple processing grace period.`);
      continue;
    }
    for (const certificate of owned.certificates) {
      if (["DISTRIBUTION", "IOS_DISTRIBUTION"].includes(certificate.attributes?.certificateType)) {
        await request(token, "DELETE", `/v1/certificates/${certificate.id}`);
      }
    }
    await request(token, "DELETE", `/v1/profiles/${owned.profile.id}`);
    console.log("Released an expired SlowClaw CI signing certificate and profile.");
  }

  // The share extension's profiles use the certificates above, so only the profiles go here. The
  // newest stays for the same reason.
  const oldShares = [];
  for (const profile of old.data || []) {
    if (!/^SlowClaw CI Share \d+-\d+$/.test(profile.attributes?.name || "")) continue;
    const owner = await request(token, "GET", `/v1/profiles/${profile.id}/bundleId`);
    if (owner.data?.id === shareRecord.id) oldShares.push(profile);
  }
  oldShares.sort((left, right) =>
    Date.parse(right.attributes?.createdDate || 0) - Date.parse(left.attributes?.createdDate || 0));
  for (const profile of oldShares.slice(1)) await request(token, "DELETE", `/v1/profiles/${profile.id}`);

  const csrContent = fs.readFileSync(process.env.CERT_CSR_PATH, "utf8");
  let cert;
  try {
    cert = await request(token, "POST", "/v1/certificates", {
      data: {
        type: "certificates",
        attributes: {
          certificateType,
          csrContent
        }
      }
    });
  } catch (error) {
    try {
      const certificates = await request(token, "GET", `/v1/certificates?filter[certificateType]=${certificateType}&limit=200`);
      let ciSubjectCount = 0;
      for (const record of certificates.data || []) {
        try {
          const x509 = new crypto.X509Certificate(Buffer.from(record.attributes.certificateContent, "base64"));
          if (x509.subject.split("\n").includes("CN=SlowClaw CI")) ciSubjectCount++;
        } catch { /* Diagnostic only; never delete based on a subject match. */ }
      }
      console.error(`Signing diagnostic: ${(certificates.data || []).length} ${certificateType} certificate(s); ${ciSubjectCount} with the SlowClaw CI subject. No certificates were deleted by this diagnostic.`);
    } catch (diagnosticError) {
      console.error(`Certificate inventory unavailable: ${diagnosticError.message}`);
    }
    throw new Error(`Certificate issuance failed. Existing team certificates were left unchanged by recovery. Apple said: ${error.message}`);
  }
  const certRecord = cert.data;
  if (statePath) fs.writeFileSync(statePath, JSON.stringify({certificate: certRecord.id}), {mode: 0o600});
  fs.writeFileSync(process.env.CERT_OUT_PATH, Buffer.from(certRecord.attributes.certificateContent, "base64"));

  const createProfile = async (name, bundleRecordId) => {
    for (let attempt = 0; ; attempt++) {
      try {
        return (await request(token, "POST", "/v1/profiles", {
          data: {
            type: "profiles",
            attributes: { name, profileType: "IOS_APP_STORE" },
            relationships: {
              bundleId: { data: { type: "bundleIds", id: bundleRecordId } },
              certificates: { data: [{ type: "certificates", id: certRecord.id }] }
            }
          }
        })).data;
      } catch (error) {
        // This recovery trial is intentionally non-destructive. Report the
        // profile error without revoking any team signing asset.
        if (!error.message.includes("HTTP 500") || attempt === 2) throw error;
        console.error("Apple profile service returned HTTP 500; checking whether creation completed before retrying.");
        await new Promise(resolve => setTimeout(resolve, 5000));
        const existing = await request(token, "GET", "/v1/profiles?filter[profileType]=IOS_APP_STORE&limit=200");
        const found = (existing.data || []).find(item => item.attributes?.name === name);
        if (found) return found;
      }
    }
  };
  const writeProfile = (record, path, bundle) => {
    const content = Buffer.from(record.attributes.profileContent, "base64");
    if (!content.includes(process.env.APP_GROUP)) {
      throw new Error(`The App Group ${process.env.APP_GROUP} is not assigned to ${bundle}. Assign it under Identifiers at developer.apple.com.`);
    }
    fs.writeFileSync(path, content);
  };

  const profileRecord = await createProfile(process.env.PROFILE_NAME, bundleRecord.id);
  if (statePath) fs.writeFileSync(statePath, JSON.stringify({certificate: certRecord.id, profile: profileRecord.id}), {mode: 0o600});
  const shareProfile = await createProfile(process.env.SHARE_PROFILE_NAME, shareRecord.id);
  if (statePath) fs.writeFileSync(statePath, JSON.stringify({certificate: certRecord.id, profile: profileRecord.id, shareProfile: shareProfile.id}), {mode: 0o600});
  writeProfile(profileRecord, process.env.PROFILE_OUT_PATH, bundleId);
  writeProfile(shareProfile, process.env.SHARE_PROFILE_OUT_PATH, shareId);
  fs.writeFileSync(process.env.SHARE_PROFILE_ID_OUT_PATH, shareProfile.attributes.uuid);
  fs.writeFileSync(process.env.PROFILE_NAME_OUT_PATH, profileRecord.attributes.name);
  fs.writeFileSync(process.env.PROFILE_ID_OUT_PATH, profileRecord.attributes.uuid);
  fs.appendFileSync(process.env.GITHUB_ENV, `APPLE_PROVISIONING_PROFILE_NAME=${profileRecord.attributes.name}\n`);
  fs.appendFileSync(process.env.GITHUB_ENV, `APPLE_PROVISIONING_PROFILE_ID=${profileRecord.attributes.uuid}\n`);
})().catch((error) => {
  console.error(error.message);
  process.exit(1);
});
