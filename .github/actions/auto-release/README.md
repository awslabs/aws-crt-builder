# auto-release

Cut a release for a CRT C library (aws-c-s3, aws-c-io, ...) with the version
number computed automatically instead of chosen by hand.

A maintainer still triggers the workflow manually from the GitHub Actions UI
(`workflow_dispatch`) -- this does not release on every merge, and does not
remove the human decision of *when* to release. What it removes is manually
deciding and typing the *version number*: today that's picked by hand and
error-prone once ABI/API compatibility matters; this action derives it from
the ABI check and PR labels instead, so the bump is consistent every time.
Releasing automatically on every merge was considered and rejected -- that
would produce far more releases than any of these libraries want.

## What it does

1. **Resolve the previous release tag** -- the nearest tag whose version file
   is a plain `major.minor.patch`. A manually-cut beta/rc tag (e.g.
   `0.7.5-beta`) is skipped rather than blocking automation: it's ignored and
   the last real stable release is used instead.
2. **Check ABI** between that tag and the current ref, via
   [`check-abi`](../check-abi)'s `base-ref` override (the same action/toolchain
   PRs use for labeling, just pointed at a tag instead of a PR base).
3. **Compute the next version** (see
   [`scripts/compute-version-bump.sh`](scripts/compute-version-bump.sh) for the
   exact precedence):
   - No commits since the previous tag -> skip, no release cut (clean no-op,
     not an error).
   - ABI check returned `needs-review` (an API break -- callers fail to
     recompile) -> **fail**. Major bumps are never automated; cut that tag by
     hand.
   - Any merged PR since the previous tag carries the major PR label
     (`needs-review` by default) -> **fail**. Defense-in-depth: those PRs
     shouldn't have been merged; if one slipped through, the release refuses
     to tag a repo whose history contains an unresolved API break.
   - ABI check returned `minor` (a binary-only break) -> minor bump, no debate.
   - Otherwise, a merged PR since the previous tag labeled `minor` -> minor
     bump.
   - Otherwise -> patch bump.
   - SOVERSION is always `major.minor` of the resulting version.
4. **Write, push, tag, and publish** -- overwrites the version file, rolls
   any `.changes/preview/` fragments up into `CHANGELOG.md` (the `changelog`
   action's `rollup`), commits both in one commit, and pushes straight to
   the default branch over SSH using a deploy key fetched fresh from AWS Secrets Manager (see `deploy-key-secret-id` below),
   then tags the new commit and creates the GitHub Release with notes
   generated from the PRs merged since the previous tag. Skipped entirely if
   step 3 decided there was nothing to release.

Every case above explains itself in the run's job summary.

## Consumer requirements

Same as `check-abi` (this action calls it internally):

- **Configure AWS credentials** with ECR pull access and Secrets Manager read
  access (`secretsmanager:GetSecretValue` on `deploy-key-secret-id`), so both
  the ABI check's docker image can be pulled and the deploy key retrieved.
- **Checkout with `fetch-depth: 0`** so tag history is available.
- **Grant `contents: write`** so this action can create the release.
- **Register a deploy key with write access** on the repo (Settings -> Deploy
  keys), and store its material in AWS Secrets Manager at
  `deploy-key-secret-id`. The SecretString is expected to be a JSON blob
  with a `.private_key` field (the PEM-encoded private half of the deploy
  key), which this action reads. This is what actually authorizes the push
  to the default branch -- the job's own `github.token` never touches it,
  avoiding a standing broad-scope PAT: the repo-scoped key is fetched fresh
  each run, not a long-lived secret sitting in a user/bot account.

## Usage

Add a workflow to the library repo:

```yaml
name: Release
on:
  workflow_dispatch: {}

jobs:
  release:
    runs-on: ubuntu-24.04
    permissions:
      id-token: write      # for configure-aws-credentials OIDC
      contents: write      # to create the release
      pull-requests: read  # to scan merged PRs for the minor label
    steps:
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ secrets.CRT_CI_ROLE_ARN }}
          aws-region: us-east-1
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - name: Release
        # note: using "@main" because "@${{env.BUILDER_VERSION}}" doesn't work
        # https://github.com/actions/runner/issues/480
        uses: awslabs/aws-crt-builder/.github/actions/auto-release@main
        with:
          lib-name: aws-c-s3
```

### Inputs

| Input | Required | Default | Description |
|-------|----------|---------|-------------|
| `lib-name` | yes | — | Library name; maps to `lib<name>.so` for the ABI check. |
| `version-file` | no | `VERSION` | Path to the file holding `major.minor.patch`. |
| `major-pr-label` | no | `needs-review` | PR label that hard-fails the release if any merged PR since the previous tag carries it. Defense-in-depth against a label that shouldn't be merged in the first place. |
| `minor-pr-label` | no | `minor` | PR label that forces a minor bump when the ABI is compatible. |
| `builder-version` | no | `latest` | Builder version/channel; also the ABI docker image tag. `latest` tracks the most recent published builder release. |
| `dry-run` | no | `false` | Compute and summarize the bump/version but write/commit/tag/publish nothing. |
| `rollup-changelog` | no | `true` | Roll `.changes/preview/` fragments up into `CHANGELOG.md`. Set `false` to leave both untouched; the fragments roll up in a later release. |
| `freeze-changelog` | no | `false` | Move every release outside the minor line being released from `CHANGELOG.md` into one `.changes/<oldest>-<newest>.md`. |
| `override-abi-check` | no | `false` | Skip the ABI check and decide the bump from PR labels only: minor if any merged PR carries `minor-pr-label`, else patch. A `major-pr-label` PR still fails the release. |
| `github-token` | no | `github.token` | Token used to read PR labels and create the release. |
| `deploy-key-secret-id` | no | `github-deploy-key/<owner>/<repo>` | AWS Secrets Manager secret ID holding the deploy key for this repo. SecretString is a JSON blob whose `.private_key` field holds the PEM. |

### Outputs

| Output | Description |
|--------|-------------|
| `skip` | `"true"` if no release was cut. |
| `bump` | `"minor"` \| `"patch"`. Empty if skipped. |
| `new_version` | The released `major.minor.patch`. Empty if skipped. |
| `new_soversion` | The released `major.minor`. Empty if skipped. |

## Layout

```
auto-release/
├── action.yml                       # resolve tag -> check-abi -> compute version -> write/commit/tag/publish
├── README.md
└── scripts/
    ├── compute-version-bump.sh       # the version-bump decision + job-summary explanation
    └── cut-release.sh                # deploy key -> write VERSION, commit, push, tag, gh release create
```
