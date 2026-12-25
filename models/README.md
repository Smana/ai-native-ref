# Model catalogue

One file per model. CI builds, signs and publishes the image when a file changes on `main`.

Add a model:

1. Add its name to `models` in cloud-native-ref's `opentofu/aws/model-registry/variables.tfvars`; the owner applies.
2. Run `python3 scripts/models/weights_image.py lock <org/model> <40-character commit> <name>`.
3. Check the licence and the list of files left out, then open a PR.

After the merge, the workflow summary shows the digest a claim uses.
