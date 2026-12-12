"""Pycross internal deps."""

load("@bazel_features//:features.bzl", "bazel_features")
load("//pycross/private:internal_repo.bzl", "create_internal_repo")
load(":lock_attrs.bzl", "CONFIGURE_TOOLCHAINS_ATTRS")

def _pycross_impl(module_ctx):
    interpreter_tag = None
    toolchains_tag = None
    provider_adapters = {}
    wheel_metadata_hooks = {}

    for module in module_ctx.modules:
        for tag in module.tags.register_provider_adapter:
            if tag.name not in provider_adapters or module.is_root:
                provider_adapters[tag.name] = str(tag.adapter_bzl)
                if tag.wheel_metadata_hook_bzl:
                    wheel_metadata_hooks[tag.name] = str(tag.wheel_metadata_hook_bzl)
                elif tag.name in wheel_metadata_hooks:
                    wheel_metadata_hooks.pop(tag.name)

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

    create_internal_repo(
        toolchains_attrs = toolchains_attrs,
        provider_adapters = provider_adapters,
        wheel_metadata_hooks = wheel_metadata_hooks,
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
        "register_provider_adapter": tag_class(
            doc = "Register a provider adapter (e.g. for an alternate Python ruleset) to emit/merge extra providers on wheel libraries and proxies.",
            attrs = {
                "name": attr.string(
                    mandatory = True,
                    doc = "Unique adapter name (e.g. 'rules_py').",
                ),
                "adapter_bzl": attr.label(
                    mandatory = True,
                    doc = "Label of a .bzl file exporting `ADAPTER`.",
                ),
                "wheel_metadata_hook_bzl": attr.label(
                    doc = "Optional label of a lightweight .bzl file exporting `derive_wheel_metadata` for repo-time wheel/sdist metadata derivation.",
                ),
            },
        ),
    },
)
