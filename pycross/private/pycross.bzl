"""Pycross internal deps."""

load("@bazel_features//:features.bzl", "bazel_features")
load("//pycross/private:internal_repo.bzl", "create_internal_repo")
load(":environments.bzl", "ENVIRONMENT_ATTRS", "collect_environments")
load(":lock_attrs.bzl", "CONFIGURE_TOOLCHAINS_ATTRS")

def _pycross_impl(module_ctx):
    interpreter_tag = None
    toolchains_tag = None

    for module in module_ctx.modules:
        if module.name != "rules_pycross" and not module.is_root:
            continue

        if not interpreter_tag:
            for tag in module.tags.configure_interpreter:
                interpreter_tag = tag
                break

        if not toolchains_tag:
            for tag in module.tags.configure_toolchains:
                toolchains_tag = tag
                break

    python_interpreter_target = None
    python_defs_file = None

    if interpreter_tag.python_interpreter_target:
        python_interpreter_target = interpreter_tag.python_interpreter_target

    if interpreter_tag.python_defs_file:
        python_defs_file = interpreter_tag.python_defs_file

    if not python_interpreter_target or not python_defs_file:
        fail(
            "Both python_interpreter_target and python_defs_file must be set",
        )

    if toolchains_tag and toolchains_tag.platforms:
        # buildifier: disable=print
        print("WARNING: pycross.configure_toolchains(platforms = ...) is deprecated and has no effect; remove it from MODULE.bazel.")

    toolchains_attrs = {
        k: getattr(toolchains_tag, k)
        for k in CONFIGURE_TOOLCHAINS_ATTRS.keys()
    }

    root_environments = collect_environments(
        module_ctx.modules,
        default_glibc = toolchains_attrs["glibc_version"],
        default_musl = toolchains_attrs["musl_version"],
        default_macos = toolchains_attrs["macos_version"],
    )

    create_internal_repo(
        toolchains_attrs = toolchains_attrs,
        root_environments = root_environments,
        python_interpreter_target = python_interpreter_target,
        python_defs_file = python_defs_file,
    )

    if bazel_features.external_deps.extension_metadata_has_reproducible:
        return module_ctx.extension_metadata(reproducible = True)
    return module_ctx.extension_metadata()

pycross = module_extension(
    doc = "Configure rules_pycross.",
    implementation = _pycross_impl,
    tag_classes = {
        "configure_interpreter": tag_class(
            doc = "Configure the Python interpreter used to run rules_pycross's internal repository tools.",
            attrs = {
                "python_interpreter_target": attr.label(
                    doc = "The label to a python executable to use for invoking internal tools.",
                ),
                "python_defs_file": attr.label(
                    doc = "A label to a .bzl file that provides py_binary and py_test.",
                ),
            },
        ),
        "configure_toolchains": tag_class(
            doc = "Restrict the Python versions and set platform version constraints.",
            attrs = CONFIGURE_TOOLCHAINS_ATTRS,
        ),
        "environment": tag_class(
            doc = (
                "Declare a target environment (root module only; ignored in dependency modules) " +
                "so filtered workspaces only create repositories for the winning wheel per " +
                "declared environment and skip sdist build repositories (`pycross_sdist_repo`) " +
                "that are covered by wheels in every declared environment. Raw sdist archive " +
                "repositories stay declared so explicit `:sdist` targets continue to work. " +
                "Excluded wheel and sdist build branches point to `manual` sentinel targets " +
                "emitted inside each affected spoke repository that fail at analysis time if a " +
                "build selects them, so `bazel query` skips downloading excluded wheels and " +
                "unreferenced covered sdists and `bazel fetch --all` skips downloading excluded " +
                "wheels without altering " +
                "wheel selection order or falling back to sdist builds. Workspaces default to " +
                "`environments = [\"*\"]` (all declared environments, or unfiltered when none " +
                "are declared); dependency-module workspaces ignore their own `environments` " +
                "attribute and inherit the root module's `[\"*\"]` (except `rules_pycross`'s " +
                "internal `pycross_internal_deps` workspace)."
            ),
            attrs = ENVIRONMENT_ATTRS,
        ),
    },
)
