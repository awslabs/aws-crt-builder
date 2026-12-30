# check-abi

Dump and compare the ABI of a CRT C shared library between a head and a base
ref, and output the implied semver label (`patch` if the ABI is
backward-compatible, `minor` if it changed, `needs-review` if the API broke).
This is intended for use with the CRT C libraries (ex: aws-c-s3, aws-c-io).

This check is informational: a compatible or incompatible ABI both **succeed**
and are surfaced as the `label` output. The job fails **only** when no verdict was
produced: the image, the build or abi-compliance-checker (exit code ≥ 2)
failed. The action does not label the PR itself; the
[pre-merge checks](../../workflows/pre-merge-checks.yml) do.

## What it does

With the default public image the action needs no AWS credentials. `scripts/run.sh`:

1. **Pulls the toolchain image** `aws-crt-ubuntu-22-abi-x64`
   ([Dockerfile](../../docker-images/ubuntu-22-abi-x64/Dockerfile)) from ECR Public:
   `abi-compliance-checker`, `abi-dumper`, `universal-ctags`, `cmake` and `g++`.
2. **Runs the check in that image** — one `docker run` of `scripts/abi_check.sh`:
   1. **Download builder** — `builder.pyz`; building is the only part that needs
      builder, because builder owns the CRT dependency graph.
   2. **Build base and head refs** in parallel — both as shared libs with debug info.
   3. **Dump ABI for base and head** in parallel — scoped to public headers via `-public-headers`.
   4. **Run compliance check** — `abi-compliance-checker -binary -source -ext -strict`
      (both binary ABI *and* source/API compatibility — the latter catches
      changes like a renamed public enum constant, which are 100%
      binary-compatible but break compilation of any caller referencing the
      old name).
   5. **Publish report** — appends the verdict and the (sanitized) report body
      to the job summary.
   6. **Choose the label** — `patch`, `minor` or `needs-review`, or fail with
      no verdict. The verdict escapes the container via a marker line on the
      container's stdout (`ABI_LABEL_RESULT::<label>`), which `run.sh` greps
      out of the captured `docker run` output.

The in-container stages run as a single process because they chain state through
`$GITHUB_ENV`, which does not survive across a `docker run` boundary
(`scripts/abi_check.sh` is the orchestrator that bridges it).

## Run it anywhere

`scripts/run.sh` needs a Linux host with bash 4.4+, docker, git, `timeout` and
network access. With no `GITHUB_WORKSPACE` it clones the library, then checks it:

```sh
ABI_LIB_NAME=aws-c-common ABI_HEAD_REF=main ABI_BASE_REF=v1.0.7 \
  .github/actions/check-abi/scripts/run.sh
```

It prints `ABI_LABEL_RESULT::<label>` and exits non-zero when no verdict was
produced. Set `GITHUB_WORKSPACE` to check an existing checkout instead. The
variables are listed at the top of the script.

## Consumer requirements

The consumer workflow must **check out with `fetch-depth: 0`** before invoking
this action, so the base history is available for the worktree and
`git merge-base`.

## Scope and limitations

- **Linux (x86_64) API only.** The ABI image and toolchain are Ubuntu/apt-based,
  so the check only builds and dumps the Linux ABI surface. Public API that's
  guarded by `#if defined(_WIN32)`/Apple-only symbols (e.g. aws-c-io's
  Windows-specific and Apple-specific TLS options) is never compiled, dumped,
  or checked. A break confined to those platforms' code paths will not be
  caught by this action. This was a deliberate scope decision (most CRT public
  API is platform-agnostic), not an oversight, but it's worth knowing before
  relying on this check for a platform-specific change.
- **No submodules.** Both refs are built from a `git worktree`, which does not
  populate submodules. This is a non-issue for the `aws-c-*` libraries this
  action targets today (none use submodules for their public API surface), but
  it means this action is **not** a drop-in fit for a repo like `aws-crt-cpp`
  that does use them, without further work.
- **Default branch must be fetchable.** When triggered outside a
  `pull_request` event (and `base-ref` isn't set), the base ref is resolved via
  `git merge-base HEAD origin/<default-branch>`, taking the branch name from the
  event payload and falling back to `main`. Check out with `fetch-depth: 0` so
  it is reachable.
- **Single-library scope.** Each run diffs one library's own ABI/API against
  its own previous version. It cannot detect a break that only manifests when
  a *different* library in the dependency graph is upgraded without a
  matching redeploy (e.g. library A adds a symbol that library B starts
  calling; A's own check is correctly clean, but a consumer who upgrades B
  without upgrading A hits a runtime "undefined symbol" failure). This has
  been researched and is treated as expected, not a tooling gap: each CRT
  package versions independently, and the failure mode is a loud, immediate
  load-time error pointing at the actual missing dependency, not a silent
  misbehavior.


## Usage

```yaml
jobs:
  check-abi:
    runs-on: ubuntu-24.04
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - name: Check ABI
        id: abi
        # @main tracks this action's default branch directly, so a breaking
        # change pushed to aws-crt-builder's main affects every consumer's
        # very next CI run with no version pin to roll back to.
        uses: awslabs/aws-crt-builder/.github/actions/check-abi@main
        with:
          lib-name: aws-c-s3
          base-ref: v0.9.0
      - run: echo "ABI verdict: ${{ steps.abi.outputs.label }}"
```

### Inputs

| Input | Required | Default | Description |
|-------|----------|---------|-------------|
| `lib-name` | yes | — | Library name; maps to `lib<name>.so`. |
| `base-ref` | no | _(none)_ | Base ref to diff against, e.g. a merge-base commit or a previous release tag. When empty: the tip of the PR base branch on a pull request, otherwise the merge-base with the default branch. |
| `builder-version` | no | `latest` | Builder version/channel used to build, and the image tag. Must support `--install-only` (v0.9.105 or later). |
| `builder-source` | no | `releases` | `releases` for tags, `channels` for branch builds. |
| `builder-host` | no | CloudFront URL | Builder artifact host. |
| `image-registry` | no | `public.ecr.aws/u4v9z9t1` | Registry hosting the image. A private ECR registry needs ECR pull access. |
| `image-name` | no | `aws-crt-ubuntu-22-abi-x64` | ABI docker image name. |

## The label

The label is not abicc's raw exit code -- it's a three-way verdict computed from
each report's own structured fields (see `gate.sh`):

| Verdict | Meaning | Result |
|---------|---------|--------|
| `patch` | ABI and API are both backward-compatible | job passes, `label` is `patch` |
| `minor` | ABI changed, but API (source) is still compatible | job passes, `label` is `minor` |
| `needs-review` | API (source) compatibility is broken -- callers fail to recompile | job passes, `label` is `needs-review` |
| _(none)_ | no verdict: the image, the build or abi-compliance-checker failed | **job fails**, `label` is empty |

### Blocking merges on `needs-review`

`needs-review` is informational by itself -- the check itself still passes. The
[pre-merge checks](../../workflows/pre-merge-checks.yml) have a `verdict` job that
fails when the ABI result is `needs-review` until a person replaces the label with
`patch` or `minor`. Make that job a required check to block the merge.

## Layout

```
check-abi/
├── action.yml          # run.sh, upload artifacts, fail on no verdict
├── README.md
└── scripts/
    ├── run.sh          # pull the image, docker run the orchestrator, read the label
    ├── abi_check.sh    # in-container orchestrator (build->dump->compare->report->gate)
    ├── build.sh        # resolve base ref, worktree, build both refs (parallel)
    ├── check_constants.sh  # removed enum constants abicc misses
    ├── dump.sh         # locate both .so, abi-dump both (parallel)
    ├── compare.sh      # abi-compliance-checker; record rc/pct
    ├── report.py       # write verdict + report body to the job summary
    └── gate.sh         # map the reports to patch/minor/needs-review; fail only on tool error
```
