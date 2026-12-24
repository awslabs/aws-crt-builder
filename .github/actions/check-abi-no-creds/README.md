# check-abi-no-creds

The same ABI check as [`check-abi`](../check-abi), without AWS credentials.

`check-abi` pulls a prebuilt toolchain image from ECR, which needs the CRT CI
role. This action builds the toolchain image from the [`Dockerfile`](Dockerfile)
next to it, from public Ubuntu packages, then runs the `check-abi` scripts
(`../check-abi/scripts`) inside it. The build, dump, compare and gate stages are
shared, so both actions give the same verdict.

The action does not label the PR. It outputs `label` (`patch`, `minor` or
`needs-review`) and fails only when no verdict could be produced. The caller
needs a checkout of the PR head with `fetch-depth: 0` and passes the commit to
compare against as `base-ref`.

```yaml
- uses: actions/checkout@v4
  with: { ref: "${{ github.event.pull_request.head.sha }}", fetch-depth: 0 }
- id: abi
  uses: awslabs/aws-crt-builder/.github/actions/check-abi-no-creds@main
  with:
    lib-name: aws-c-common
    base-ref: ${{ steps.refs.outputs.base-sha }}
```

## Run it anywhere

`scripts/run.sh` needs only docker, git and network access. With no
`GITHUB_WORKSPACE` it clones the library, then checks it:

```sh
ABI_LIB_NAME=aws-c-common ABI_HEAD_REF=main ABI_BASE_REF=v1.0.7 \
  .github/actions/check-abi-no-creds/scripts/run.sh
```

It prints `ABI_LABEL_RESULT::<label>` and exits non-zero when no verdict was
produced. Set `GITHUB_WORKSPACE` to check an existing checkout instead. The
variables are listed at the top of the script.

## Cost

Each run builds the toolchain image (an `apt-get` install) instead of
pulling it.
