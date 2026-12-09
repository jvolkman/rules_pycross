"""Helper rule for building synthetic .whl files in tests."""

def _test_wheel_impl(ctx):
    norm_name = ctx.attr.package_name.replace("-", "_")
    out = ctx.actions.declare_file("{}-{}-py3-none-any.whl".format(norm_name, ctx.attr.package_version))
    args = ctx.actions.args()
    args.add("--name", ctx.attr.package_name)
    args.add("--version", ctx.attr.package_version)
    args.add("--files-json", json.encode(ctx.attr.contents))
    args.add("--output", out)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [args],
        outputs = [out],
        mnemonic = "MakeTestWheel",
    )
    return [DefaultInfo(files = depset([out]))]

test_wheel = rule(
    implementation = _test_wheel_impl,
    attrs = {
        "contents": attr.string_dict(mandatory = True),
        "package_name": attr.string(mandatory = True),
        "package_version": attr.string(mandatory = True),
        "_tool": attr.label(
            default = Label("//tests/py_executable:make_test_wheel"),
            cfg = "exec",
            executable = True,
        ),
    },
)
