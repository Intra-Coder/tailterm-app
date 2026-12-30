#!/usr/bin/env bash
# From the repository root, after building RemoteScreen.
set -eu
modules=${1:-"$(swift build --package-path ios/Packages/RemoteScreen --show-bin-path)/Modules"}
typecheck() {
    swiftc -swift-version 6 -I "$modules" -I ios/Packages/Machines/Sources/COpenSSL \
        -I "${modules%/Modules}/CVNC.build" -typecheck - <<SWIFT
import Access
import Machines
import PrivateRoute
import RemoteScreen
func client(_ access: SSHAccess, _ machine: Machine, _ ui: any AccessUI,
            _ attempt: RouteAttempt, _ bytes: LoopbackChannel, _ verified: VerifiedLink) async throws {
    $1
}
SWIFT
}
typecheck 'let route = PrivateRoute(access: access)
           let link = try await route.connect(RouteAttempt(machine), ui: ui)
           _ = await RemoteScreen.open(link)'
reject() {
    if output=$(typecheck "$1" 2>&1) || ! grep -Eq "$2" <<< "$output"; then
        printf 'Unexpected result for %s\n%s\n' "$1" "$output" >&2
        return 1
    fi
    echo "Rejected $1"
}
hidden='inaccessible|cannot be constructed|no accessible initializers|no exact matches|protected by .*SPI'
reject '_ = VerifiedLink()' "$hidden"
reject '_ = verified.consume()' "$hidden|has no member"
reject '_ = LoopbackChannel()' "$hidden"
reject '_ = RouteAttempt(machine, host: "other")' 'extra argument'
reject '_ = RemoteScreen(link: bytes)' "$hidden"
reject '_ = await RemoteScreen.open(bytes)' 'cannot convert'
# Only the presentation target links the three packages. The list, Session and Files have no
# entry point to this route. The doubles of Access remain exclusive to the hosted unit tests.
doubles='      - Packages/Access/Sources/AccessTesting'
names='PrivateRoute|RemoteScreen|RemoteControl|AccessTesting'
disconnected() {
    local project=$1/ios/project.yml found=0 status=0
    if [[ -f $project ]]; then
        # The hosted tests stay a test bundle that no alias, template or dependency can carry
        # to another target: their keys, the anchors and the mentions of their name are fixed.
        awk -v doubles="$doubles" -v names="$names" '
            /^[^ #]/ { section = $0; target = list = "" }
            /^  [^ #]/ { target = $0; list = "" }
            /^    [^ #]/ { list = $0 }
            { tests = section == "targets:" && target == "  TailtermTests:" }
            tests && list == "    sources:" && $0 == doubles { next }
            section == "packages:" && /^  (PrivateRoute|RemoteScreen|RemoteControl):$/ {
                if (++declared[$0] == 1) next
            }
            section == "packages:" && /^    path: Packages\/(PrivateRoute|RemoteScreen|RemoteControl)$/ {
                if (++paths[$0] == 1) next
            }
            section == "targets:" && target == "  Tailterm:" && list == "    dependencies:" &&
                /^      - package: (PrivateRoute|RemoteScreen|RemoteControl)$/ {
                if (++dependencies[$0] == 1) next
            }
            section == "schemes:" && target == "  TailtermProva:" &&
                /^            - RemoteScreenUITests\/test[A-Za-z]+$/ { next }
            { fault = $0 ~ names }
            /&/ && $0 != "        UISupportedInterfaceOrientations: &orientations" { fault = 1 }
            /TailtermTests/ && $0 != "  TailtermTests:" &&
                $0 != "      testTargets: [TailtermTests, TailtermUITests]" { fault = 1 }
            tests && /^    [^ #]/ &&
                !/^    (type: bundle\.unit-test|platform: iOS|sources:|settings:|dependencies:)$/ { fault = 1 }
            fault {
                print FILENAME ":" FNR ":" $0
                found = 1
            }
            END { exit found }' "$project" || found=1
    else
        echo "ios/project.yml does not exist. No app project graph to inspect."
    fi
    if [[ -d $1/ios/App ]]; then
        grep -REn "$names" "$1/ios/App" --exclude-dir=RemoteScreen |
            grep -vE '/TailtermApp.swift:[0-9]+: +\.presentingRemoteScreenExample\(\)$' ||
            status=$?
        [[ $status == 1 ]] || found=1
        status=0
        if [[ -d $1/ios/App/RemoteScreen ]]; then
            grep -REn 'AccessTesting|@_spi' "$1/ios/App/RemoteScreen" || status=$?
            [[ $status == 1 ]] || found=1
        fi
    fi
    return "$found"
}
disconnected .
[[ -f ios/project.yml && -d ios/App ]] || exit 0
# Each case edits a copy with sed. The check must refuse it and print the line at fault.
copies=$(mktemp -d)
trap 'rm -rf "$copies"' EXIT
refuse() { # case, file, edit, line at fault
    local copy=$copies/ios output
    rm -rf "$copy"
    mkdir "$copy"
    cp -R ios/project.yml ios/App "$copy"
    sed -i.before "$3" "$copy/$2"
    if cmp -s "$copy/$2" "$copy/$2.before"; then
        echo "The edit changed nothing: $1" >&2
        return 1
    fi
    rm "$copy/$2.before"
    if output=$(disconnected "$copies" 2>&1) || ! grep -Eq "/$2:[0-9]+:$4\$" <<< "$output"; then
        printf 'Accepted: %s\n%s\n' "$1" "$output" >&2
        return 1
    fi
    echo "Refused $1"
}
break=$'\\\n'
app='/^  Tailterm:$/,/^    dependencies:$/'
tests='/^  TailtermTests:$/,/^  TailtermUITests:$/'
interface='/^  TailtermUITests:$/,$'
access="      - package: Access${break}        product: AccessTesting"
refuse 'the doubles in the app' project.yml \
    "$app s|^      - App\$|&$break$doubles|" "$doubles"
refuse 'the doubles in the UI tests' project.yml \
    "$interface s|^    sources: .*|    sources:$break      - UITests$break$doubles|" "$doubles"
refuse 'AccessTesting as a dependency of the app' project.yml \
    "/^  Tailterm:\$/,/^    scheme:\$/ s|^      - package: Access\$|$access|" '        product: AccessTesting'
refuse 'AccessTesting as a dependency of the UI tests' project.yml \
    "$interface s|^      - target: Tailterm\$|&$break$access|" '        product: AccessTesting'
refuse 'AccessTesting as a dependency of the hosted tests' project.yml \
    "$tests s|^      - target: Tailterm\$|&$break$access|" '        product: AccessTesting'
refuse 'the doubles as a dependency of the hosted tests' project.yml \
    "$tests s|^      - target: Tailterm\$|&$break$doubles|" "$doubles"
refuse 'the hosted tests as a dependency of the app' project.yml \
    "/^  Tailterm:\$/,/^    scheme:\$/ s|^      - package: Access\$|&$break      - target: TailtermTests|" \
    '      - target: TailtermTests'
refuse 'the doubles through an alias of their list' project.yml \
    "$tests s|^    sources:\$|& \\&-hosted|" '    sources: &-hosted'
refuse 'the doubles through an alias of every target' project.yml \
    "s|^targets:\$|&$break  \\&all|" '  &all'
refuse 'the doubles in a template with the name of the hosted tests' project.yml \
    "s|^targets:\$|targetTemplates:$break  TailtermTests:$break    sources:$break$doubles$break&|" "$doubles"
for type in 'type: application' '"type": application' 'type : application' 'templates: [App]' '<<: *app'; do
    refuse "the doubles in hosted tests with $type" project.yml \
        "$tests s|^    type: .*|    $type|" "    $(sed 's/[][*]/\\&/g' <<< "$type")"
done
for module in PrivateRoute RemoteScreen RemoteControl; do
    refuse "the package $module in the project" project.yml \
        "s|^packages:\$|&$break  $module:$break    path: Packages/$module|" "  $module:"
    refuse "the sources of $module in the hosted tests" project.yml \
        "$tests s|^$doubles\$|&$break      - Packages/$module/Sources/$module|" \
        "      - Packages/$module/Sources/$module"
done
for module in PrivateRoute RemoteScreen RemoteControl AccessTesting; do
    refuse "$module in the code of the app" App/TailtermApp.swift "1s|^|import $module$break|" "import $module"
done
