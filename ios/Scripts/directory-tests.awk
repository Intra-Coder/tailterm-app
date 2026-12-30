# Kotlin test declarations may share the annotation line or follow other
# annotations. Do not silently drop a test with an unsupported declaration.
{ sub(/\/\/.*/, "") }
/(^|[[:space:]])@(org\.junit\.)?Test([^[:alnum:]_]|$)/ {
    if (pending) exit 1
    pending = 1
}
pending && /(^|[[:space:]])fun[[:space:]]+/ {
    sub(/^.*fun[[:space:]]+/, "")
    if (!match($0, /^[[:alnum:]_]+[[:space:]]*\(/)) exit 1
    sub(/[[:space:]]*\(.*/, "")
    print
    pending = 0
    count++
}
END { if (pending || !count) exit 1 }
