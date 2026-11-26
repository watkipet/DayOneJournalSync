# Converter update service

Status: proposed public specification and deployment recommendation. Production source, Codex skills, workflows, infrastructure, signing keys, and release credentials belong in private systems. This document specifies the interfaces another operator can implement.

## Recommendation

Use **GitHub Actions in a private repository** for release detection, candidate generation, and fixture verification. Start with GitHub-hosted macOS for repeatable jobs. Use **one controlled Apple silicon Mac or macOS VM** for tests that need the exact vendor build, a logged-in desktop, Keychain, Accessibility, Shortcuts, or a preserved prior installation. Start Codex automatically when a real build becomes available. Require independent validation and approval before a candidate can reach client Macs.[^github][^vm][^codex]

Use **private Azure Blob Storage** for signed metadata and immutable converter packs if Azure is already a fit. Serve downloads through an authenticated, read-only gateway. A gateway on Azure Container Apps can validate user identity and read Blob Storage using its own managed identity over a virtual network and private endpoint. The initial service needs object storage and signed catalogs. Keep release history in the private repository and build evidence with the artifacts. Add a database only if an actual operational need emerges, such as entitlement records or concurrent approval tracking.[^azure]

## Public update contract

The existing client supports an explicit URL or file plus an independently supplied SHA-256 digest. It stages and verifies the pack, checks schema compatibility, and atomically replaces the active converter pointer. The automatic discovery, signature verification, and authenticated download below require a client release before deployment. [Current pack installer](../Sources/JournalSync/ConverterPack.swift) · [Current command](../README.md#xml-archives-and-converter-updates)

### Transport and trust

- Serve The Update Framework (TUF) metadata and targets over HTTPS. Ship a trusted initial root with the client. An alternate operator must enroll a different root through a trusted channel and use a separate local trust state. A server-provided first root has no authority by itself.
- Follow TUF's root, timestamp, snapshot, and targets verification workflow. The updater checks signatures, expiration, hash, length, and version consistency. Persist the trusted versions between runs. Keep the root keys offline with a threshold and separate the online timestamp signer from target approval keys. Review a maintained TUF implementation such as go-tuf v2 for an updater helper, including its macOS packaging and conformance.[^tuf]
- The gateway serves only approved metadata and targets. An internet-reachable route for users can still require authentication. Use browser-based OAuth authorization code with PKCE for enrollment when distributing to individual users or managed access for an internal pilot. Store refresh credentials in the user's Keychain, use short-lived access tokens, and authorize both metadata and pack requests. Apply user authorization before any shared cache hit, or disable shared caching for authenticated responses. Keep identity tokens outside URLs and logs. Signed package metadata also protects integrity after a user is authorized.[^auth]
- Users necessarily receive converter bytes to run them. The service can restrict who downloads builds, while the server implementation, pre-release artifacts, prompt instructions and signing infrastructure stay private. If anonymous downloads are ever desired, publish only signed release artifacts through a separate distribution surface.

### Signed compatibility catalog

Use a signed TUF target such as `compatibility/index-v1.json` as a provider-neutral catalog. TUF metadata establishes the hash and length of the catalog and each pack. A catalog record identifies an exact compatibility tuple and a specific pack target. Suggested catalog shape with illustrative values:

```json
{
  "schemaVersion": 1,
  "mappings": [
    {
      "adapter": "apple-journal-export",
      "bundleIdentifier": "com.apple.journal",
      "version": "2.0",
      "build": "49.120.2",
      "packFormat": 1,
      "minimumBridgeVersion": "0.1.0",
      "target": "packs/journal-converters-2026.11.26.1.json"
    }
  ],
  "revokedTargets": []
}
```

Use a separate adapter and version/build namespace for the Day One account CLI. Model an OS build, architecture, or channel as an additional selector only where behavior differs. Require a single unambiguous record for each supported tuple and client version. The record must agree with the downloaded pack's manifest. Publish the legacy-supported mappings together with the new ones when one pack replaces the active pack for both platforms. Bundled decoder identifiers are a client capability, so a novel decoder or schema migration requires an app release. [Installed-build matching](../Sources/JournalSync/Compatibility.swift) · [Pack manifest](../Sources/JournalSync/Formats/manifest.json)

### Client update behavior

1. Inspect installed versions locally at service start and when the app build changes. Check promptly on a new tuple and approximately daily otherwise, adding jitter. Reuse HTTP validators as useful and retry outages with bounded backoff. Local matching lets the gateway avoid collecting installed app builds. Requests carry no journal data.
2. Verify TUF metadata and select a compatible catalog record. Verify the full target before parsing it. Stage it privately and enforce file count, per-file and total size, valid names, manifest agreement, and deterministic validation before switching the pointer. Recheck installed versions inside the activation transaction.
3. Keep the last verified compatible pack on a transient outage or rejected candidate. A build with no approved match pauses its adapter and surfaces a status. A verified revocation blocks use of the affected pack. Expired metadata blocks promotions and reports staleness. Set a documented offline grace period for already verified packs, then pause use if the client cannot refresh trust. Define the offline rule separately from emergency revocation, which a disconnected client cannot learn about until it reconnects.
4. Publish versioned artifacts first and the signed timestamp last so users observe a complete set. To restore a previously reviewed pack, publish newer signed metadata pointing to the approved older content, provided it matches the installed build. Keep previous versioned objects long enough for recovery. Use a short cache lifetime for the timestamp, and immutable names for pack objects. Keep format activation separate from approved journal writes.[^tuf]

### Converter safety

XSLT and its supporting schemas affect execution on a user's Mac. Restrict the accepted language and run the transformation in an isolated helper with access only to its input, validated local pack files, and output. Deny arbitrary file and network reads, writes, extension functions and resources, and schema or stylesheet references outside the staged pack. Resolve allowed include/import paths through a restricted loader. Enforce process time, memory, output and recursion limits. Apply the policy before any validation of a user's real master. Existing subprocess flags are a useful baseline. The future automatic updater also needs a controlled resolver and isolation for local file access. Never use a converter pack to distribute executables or scripts.[^xslt]

## Private production workflow

```mermaid
flowchart LR
    Signal["Vendor release signal"] --> Probe["Controlled Mac observes real app build"]
    Probe --> Fixture["Sanitized synthetic fixture and version tuple"]
    Fixture --> Candidate["Private Codex job proposes mapping"]
    Candidate --> Verify["Independent fixture and policy checks"]
    Verify --> Review["Approval for exact artifact digest"]
    Review --> Sign["Isolated signer and promotion job"]
    Sign --> Store[("Private object storage")]
    Store --> Gateway["Authenticated read-only gateway"]
    Gateway --> Client["Mac verifies and activates compatible pack"]
```

| Stage | Input and output contract |
| --- | --- |
| Discover | Poll Day One Mac release notes, releases of the separate account CLI, and Apple macOS release records. A signal schedules a probe. Record declared version, observed bundle identifier/build, OS build, channel and evidence digest. Day One says its App Store updates can roll out gradually. Treat a release announcement as a signal, and verify the installed build before claiming support.[^vendors] |
| Capture | Install through supported vendor channels on a controlled Mac. Use disposable accounts and synthetic entries. Capture the smallest representative exports or structural observations needed for regression. Preserve a previous known-good fixture. Allow a normal login or approval handoff if the vendor requires it. |
| Propose | Run a pinned `codex exec` job with private repo-local skills and a schema-checked output. Supply normalized records, sanitized fixtures and the existing public converter contract. The job produces a narrowly scoped XSLT/manifest patch plus a compatibility report, or reports blocked. Keep durable progress keyed by the observed adapter/version/build and fixture digest.[^codex] |
| Verify | Use fixed, independent checks for both legacy and new formats. Test missing fields, special characters, corrupted inputs, attachments and timestamps where supported. Check round trips, schema drift, backward compatibility, size bounds, and no access outside the isolated converter workspace. Validate actual app behavior on the controlled Mac when the change affects a live interface. |
| Promote | An authorized maintainer approves the exact verified digest. A separate short-lived publisher then signs release metadata and uploads the matching artifacts. Record source revision, fixture identifiers, validation outcomes, builder identity and pack digest in a private provenance record. Never give the candidate job credentials for the release repository, gateway administration or signing. Scope production identities to the promotion workload.[^slsa][^github-security] |

Automate detection, candidate creation and checks before automating promotion. A reasonable initial target is to start checks within 15–30 minutes of observing an installable build, with a manual dispatch path. GitHub scheduled workflows can be delayed or dropped under load. A cadence target is therefore separate from a release-time guarantee. Deduplicate repeated signals, retain failures, and alert when a build stays unsupported or a scheduled check stops arriving.[^schedule]

### Prompt injection boundary

Treat vendor text, exports, HTML, bundle strings, test fixtures, and error logs as input data. Release notes can trigger deterministic version discovery. They cannot supply prompts, commands, dependencies or new authority. Normalize bounded fields before including them in model context, strip unrelated text and markup, and refuse ambiguous input. Maintain approved skills and `AGENTS.md` in a protected private revision outside the evidence workspace. Feed the agent only synthetic or sanitized material and review provider data handling for sensitive instructions.[^codex][^data]

The agent may propose changes only to the allowed converter files. Its checkout is isolated, with bounded scratch space and no access to production networks, user journals, signing identities, or credentials beyond a scoped model connection. Provenance and verdicts are generated by a separate verifier. An LLM assessment cannot replace deterministic gate results or change approvals. Private code reduces exposure. The containment comes from these boundaries and the separate release authority.[^github-security][^slsa]

## Where to run macOS jobs

| Option | Fit | Limits to check |
| --- | --- | --- |
| GitHub-hosted macOS job in a private repo | First choice for Swift, XSLT, export fixtures, and Codex jobs that actually need macOS. Use standard Apple silicon runners to start.[^github] | Ephemeral runner images change. Check image inventory and billing. GitHub documents no nested virtualization or Azure private networking on macOS larger runners. Validate any needed GUI, app availability and login behavior independently. |
| Owned Apple silicon Mac with a controlled VM | First choice for a durable vendor installation and a GUI session when you already have suitable hardware.[^vm] | Plan resets, separate test accounts, access revocation, runner updates, and recovery. Apple documents that moving or concurrently cloning an iCloud-enabled VM can change its identity and require reauthentication. |
| Managed Mac hosting with single-use runners | Evaluate MacStadium Orka if multiple supported baselines or on-demand isolated Mac guests become necessary.[^mac-hosts] | Compare minimum commitment and operational setup with the cost of maintaining one Mac. Use a private runner group and a separately controlled GUI test identity. |
| AWS EC2 Mac | Consider when AWS networking and account operations are already in place.[^mac-hosts] | Dedicated Apple hosts have a documented 24-hour minimum allocation. Compare that commitment with your duty cycle. |

GitHub can orchestrate all these lanes. Run detection, text-only Codex work, provenance, and release metadata signing on Linux where macOS is unnecessary. If Blob Storage is reachable only through a private endpoint, put the promotion job on a network that can reach it, for example an isolated Azure Linux job or a service with a managed identity. OIDC establishes the workflow identity. It does not provide a network path. Verify whether your GitHub plan supports the intended private-environment approval rules. If it doesn’t, enforce approval in a protected promotion mechanism outside the candidate workflow.[^github][^github-security][^approval][^azure-oidc]

## Hosting comparison

| Option | Use when | Main trade-off |
| --- | --- | --- |
| Azure Blob Storage + authenticated Container Apps gateway | Azure identity and operations are already available, or you want one managed stack for a small authenticated rollout.[^azure] | Pay for storage, operations, network and gateway resources. Run behind private networking for the origin. Start without a dedicated CDN and add one only when measurements justify it. |
| Azure Front Door Premium | You need a managed edge, WAF or Private Link to a supported origin at scale.[^frontdoor] | Premium adds a fixed base fee. Origin privacy and viewer authorization are separate. Microsoft currently documents managed identity origin authentication as a preview for supported non-Private Link origins and JWT edge authentication as preview. Plan on gateway authorization unless those features meet production requirements. |
| Private Amazon S3 + CloudFront | AWS is already the operational home and signed delivery at the edge is useful.[^aws] | CloudFront's Origin Access Control protects the bucket and signed URLs or cookies gate viewers. An identity/entitlement layer still authorizes which viewers receive them. |
| Cloudflare R2 + Worker gateway | You already operate Cloudflare and prefer a small object gateway with no R2 internet egress fee.[^r2] | Worker and object operations still count toward cost. R2 S3-style presigned URLs use its S3 endpoint. Use a gateway for a branded authenticated endpoint. |

For a pilot with 1,000 daily active clients, one daily timestamp check is about 30,000 checks per 30 days before retries. A single rollout at the current 1 MiB client pack ceiling would deliver about 1 GiB of pack data. Compare regional storage requests, gateway compute, private networking, signing operations, runner minutes, and any CDN base fee. Measure actual demand before adding a database or premium edge tier.

## Recommended implementation order

1. Implement client signature verification, constrained XSLT execution, and a local TUF test repository. Verify stale, revoked, oversized, incompatible and partially published updates.
2. Pilot private object storage and authenticated downloads for a small invited group. Exercise key rotation, match failure, outage and rollback before broad enrollment.
3. Add private release detection, the Mac acquisition lane, and Codex candidate generation. Enable protected promotion only after confirming which vendor workflows can run without a login or approval handoff.
4. Track detection delay, time to a verified pack, version coverage, rejected updates and recovery time. Retain operational metrics without storing journal content.

[^github]: GitHub, [GitHub-hosted runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) and [macOS 26 arm64 image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md), accessed 2026-11-26.
[^vm]: Apple, [Running macOS in a virtual machine on Apple silicon](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon) and [Using iCloud with macOS virtual machines](https://developer.apple.com/documentation/virtualization/using-icloud-with-macos-virtual-machines), accessed 2026-11-26.
[^codex]: OpenAI, [Non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode), [Build skills](https://learn.chatgpt.com/docs/build-skills), and [Using skills to accelerate OSS maintenance](https://developers.openai.com/blog/skills-agents-sdk), accessed 2026-11-26.
[^data]: OpenAI, [Data controls in the OpenAI platform](https://developers.openai.com/api/docs/guides/your-data), accessed 2026-11-26. Retention depends on the service and organizational configuration.
[^azure]: Microsoft, [Container Apps networking](https://learn.microsoft.com/en-us/azure/container-apps/networking), [managed identities](https://learn.microsoft.com/en-us/azure/container-apps/managed-identity), [authentication](https://learn.microsoft.com/en-us/azure/container-apps/authentication), and [private endpoints for Azure Storage](https://learn.microsoft.com/en-us/azure/storage/common/storage-private-endpoints), accessed 2026-11-26.
[^tuf]: The Update Framework, [specification](https://theupdateframework.github.io/specification/latest/), [roles and metadata](https://theupdateframework.io/docs/metadata/), and [Go implementation](https://github.com/theupdateframework/go-tuf), accessed 2026-11-26.
[^auth]: IETF, [OAuth 2.0 for Native Apps](https://www.rfc-editor.org/rfc/rfc8252.html) and [OAuth 2.0 Security Best Current Practice](https://www.rfc-editor.org/rfc/rfc9700.html), accessed 2026-11-26. Microsoft, [Static Content Hosting pattern](https://learn.microsoft.com/en-us/azure/architecture/patterns/static-content-hosting), accessed 2026-11-26.
[^xslt]: libxslt, [Security framework](https://gnome.pages.gitlab.gnome.org/libxslt/devhelp/libxslt-security.html), accessed 2026-11-26. See also the bridge's [current transformation runner](../Sources/JournalSync/XML.swift).
[^vendors]: Day One, [Mac release notes](https://dayoneapp.com/guides/release-notes/mac-release-notes/) and [account CLI releases](https://github.com/Automattic/DayOne-Cli/releases). Apple, [security release record](https://support.apple.com/en-us/100100). Accessed 2026-11-26.
[^slsa]: SLSA, [Verifying build artifacts](https://slsa.dev/spec/v1.2/verifying-artifacts), accessed 2026-11-26.
[^github-security]: GitHub, [Secure use](https://docs.github.com/en/actions/reference/security/secure-use) and [Self-hosted runners](https://docs.github.com/en/actions/reference/runners/self-hosted-runners), accessed 2026-11-26.
[^schedule]: GitHub, [Events that trigger workflows](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule), accessed 2026-11-26.
[^approval]: GitHub, [Deployments and environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#required-reviewers), accessed 2026-11-26.
[^azure-oidc]: Microsoft, [Authenticate to Azure from GitHub Actions with OpenID Connect](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect), accessed 2026-11-26.
[^mac-hosts]: MacStadium, [Orka](https://macstadium.com/orka), and AWS, [EC2 Mac instances](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-mac-instances.html), accessed 2026-11-26.
[^frontdoor]: Microsoft, [Front Door pricing](https://azure.microsoft.com/en-us/pricing/details/frontdoor/), [origin protection and edge authentication](https://learn.microsoft.com/en-us/azure/frontdoor/origin-security), and [managed identity origin authentication](https://learn.microsoft.com/en-us/azure/frontdoor/origin-authentication-with-managed-identities), accessed 2026-11-26.
[^aws]: AWS, [CloudFront private content](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-overview.html), accessed 2026-11-26.
[^r2]: Cloudflare, [R2 architecture](https://developers.cloudflare.com/r2/how-r2-works/) and [presigned URL constraints](https://developers.cloudflare.com/r2/api/s3/presigned-urls/), accessed 2026-11-26.
