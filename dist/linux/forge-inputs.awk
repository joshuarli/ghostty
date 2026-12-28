# Lists each live link input and its owner, and rejects any that is not Zig,
# Forge or Crabc code. Reads Forge's codegen log, then the rust-lld map, with
# out, lib and sys naming Cargo's, the Rust sysroot's and Crabc's directories.
function reject(reason) {
    print "Ghostty link: " reason > "/dev/stderr"
    failed = 1
}

NR == FNR {
    if ($1 == "[forge]" && $2 == "cgu" && $8 == "backend") {
        sub(/:$/, "", $3)
        forge[$3] = 1
    }
    next
}

# Column 5 names the input section: object or archive(member), then :(.section).
/:\(/ {
    input = $5
    sub(/:\(.*/, "", input)
    if (input == "<internal>" || seen[input]++) next
    file = input
    sub(/\(.*/, "", file)
    member = substr(input, length(file) + 2)
    sub(/\)$/, "", member)
    object = member == "" ? file : member
    sub(/^.*\//, "", object)

    owner = ""
    if (index(file, out "/") == 1) {
        # Rust names an object CRATE-HASH.UNIT.rcgu.o, or .rcgu.asm.o for global assembly.
        unit = object
        if (file ~ /\/libghostty_wayland_client-[0-9a-f]+\.rlib$/ && object ~ /^(ghostty|compiler_rt)\.o$/) {
            owner = "zig"
        } else if (sub(/\.rcgu(\.asm)?\.o$/, "", unit) && sub(/^[^.]*\./, "", unit) && unit in forge) {
            owner = "forge"
        }
    } else if (index(file, lib "/") == 1) {
        if (object ~ /\.rcgu(\.asm)?\.o$/) owner = "forge-std"
    } else if (index(file, sys "/") == 1) {
        if (object ~ /^(rcrt1|crti|crtn)\.o$/ || (file == sys "/libc.a" && object ~ /\.rcgu\.o$/)) owner = "crabc"
    }
    if (owner == "") reject("unexpected object " input)
    count[owner]++
    print owner "\t" input
}

END {
    if (count["zig"] != 2 || !count["forge"] || !count["forge-std"] || !count["crabc"]) reject("missing inputs")
    exit failed
}
