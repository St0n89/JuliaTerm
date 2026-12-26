#!/usr/bin/env bash
# JuliaTerm build driver.
#
# Builds a full Termux fork named com.st0n89.juliaterm ("JuliaTerm"): single APK
# with an embedded minimal bootstrap (bash, coreutils, curl, git, proot, proot-distro)
# plus the juliaterm-scripts package (julia / julia-update wrappers that set up
# a Debian proot with juliaup on first run).
#
# Usage: build-juliaterm.sh [generator-clone-dir]
#   The termux-generator-fork must be cloned first (CI clones it at a pinned
#   commit). All work happens inside that clone.
#
# SPDX-License-Identifier: GPL-3.0-or-later
# The generated APK is a GPLv3 derivative of termux-app.
# Build orchestration adapted from https://github.com/Netsnake-TN/termux-generator-fork
# (itself a fork of robertkirkman/termux-generator).

set -e -u -o pipefail

JULIATERM_HOME="$(cd "$(dirname "$0")" && pwd)"
GENERATOR_HOME="${1:-$JULIATERM_HOME/generator}"
cd "$GENERATOR_HOME"

export TERMUX_GENERATOR_HOME="$GENERATOR_HOME"
export CI=true

source "$GENERATOR_HOME/scripts/termux_generator_utils.sh"
source "$GENERATOR_HOME/scripts/termux_generator_steps.sh"

export TERMUX_APP__PACKAGE_NAME="com.st0n89.juliaterm"
export TERMUX_APP_TYPE="f-droid"
export TERMUX_GENERATOR_PLUGIN=""
# The generator's step functions reference these; its own build-termux.sh
# defines them, but we source the functions directly, so define them here
# (empty = SSH bundling disabled) or set -u kills the build.
export ENABLE_SSH_SERVER=""
export DEFAULT_PASSWORD="changeme"
# git is embedded on purpose: `pkg install git` is broken in this
# forked app id (Termux repo debs carry ./data/data/com.termux paths
# that dpkg cannot stat under com.st0n89.juliaterm -> Permission
# denied), so every tool we ship must be built into the bootstrap.
# The dependency closure (libcurl, openssl, pcre2, libexpat,
# libiconv, ...) is resolved and built automatically.
ADDITIONAL_PACKAGES="juliaterm-scripts,less,ca-certificates,git"
BOOTSTRAP_ARCHITECTURES="aarch64"
export DISABLE_BOOTSTRAP_SECOND_STAGE=1

# Only the main terminal app; no add-on apps.
DISABLE_TERMINAL=""
export DISABLE_TASKER=1 DISABLE_FLOAT=1 DISABLE_WIDGET=1 DISABLE_API=1
export DISABLE_BOOT=1 DISABLE_STYLING=1 DISABLE_GUI=1 DISABLE_X11=1

# Trimmed download: termux-packages + termux-app (+ termux-am-library, which
# termux-app needs as a local project via the local-termux-am-library patch).
# termux-packages is PINNED: runs #25/#26 (2026-11-23) both died ~23 min
# into the bootstrap build with inputs identical to the green runs
# #22/#23/#24 - floating master had picked up a breaking change
# overnight. The pinned commit (2026-11-22 19:00:47 UTC) is an ancestor
# of the exact trees all three green runs build against. Bump the pin
# DELIBERATELY (retest!), never incidentally.
# termux-app and termux-am-library stay on floating master on purpose:
# their drift surfaces as our loud anchor failures, and pinning them
# would freeze the app patches' context instead.
JULIATERM_TERMUX_PACKAGES_REF=751558c4a54613ca8441d66db846ec94d72096ce

download() {
    git init termux-packages-main
    git -C termux-packages-main remote add origin https://github.com/termux/termux-packages.git
    git -C termux-packages-main fetch --depth 1 origin "$JULIATERM_TERMUX_PACKAGES_REF"
    git -C termux-packages-main checkout FETCH_HEAD
    # fontconfig 2.18.4 (run #33, 2026-12-22): GitLab regenerated the
    # auto-generated archive tarball (same tag, new bytes) -> checksum
    # mismatch in apt's fontconfig dependency. Upstream master still pins
    # the old SHA (checked 2026-12-23). Switch to the immutable release
    # artifact (GitLab generic package; the file BLFS/Void use), sha256
    # confirmed by BOTH FreeBSD ports distinfo and Void Linux. REMOVE
    # when the termux-packages pin is deliberately bumped past an
    # upstream fix.
    local fc_build="termux-packages-main/packages/fontconfig/build.sh"
    grep -Fq 'archive/$TERMUX_PKG_VERSION/fontconfig-$TERMUX_PKG_VERSION.tar.gz' "$fc_build" \
        || { echo "[juliaterm] fontconfig SRCURL anchor missing"; exit 1; }
    grep -Fq 'TERMUX_PKG_SHA256=cecf4125622ed674d5630b6deaeff43e3695afe197bdcc560363a1820d858112' "$fc_build" \
        || { echo "[juliaterm] fontconfig SHA256 anchor missing"; exit 1; }
    sed -i 's|fontconfig/fontconfig/-/archive/\$TERMUX_PKG_VERSION/fontconfig-\$TERMUX_PKG_VERSION\.tar\.gz|api/v4/projects/890/packages/generic/fontconfig/$TERMUX_PKG_VERSION/fontconfig-$TERMUX_PKG_VERSION.tar.xz|' "$fc_build"
    sed -i 's|TERMUX_PKG_SHA256=cecf4125622ed674d5630b6deaeff43e3695afe197bdcc560363a1820d858112|TERMUX_PKG_SHA256=95013637eff5f81d4871dd16cd098c273264c16d0f9f0b27cc43b81b2794bee3|' "$fc_build"
    grep -Fq 'api/v4/projects/890/packages/generic/fontconfig' "$fc_build" \
        || { echo "[juliaterm] fontconfig SRCURL rewrite failed"; exit 1; }
    grep -Fq 'TERMUX_PKG_SHA256=95013637eff5f81d4871dd16cd098c273264c16d0f9f0b27cc43b81b2794bee3' "$fc_build" \
        || { echo "[juliaterm] fontconfig SHA256 rewrite failed"; exit 1; }
    git clone --depth 1 https://github.com/termux/termux-app.git termux-apps-main/termux-app
    git clone --depth 1 https://github.com/termux/termux-am-library.git termux-apps-main/termux-am-library
    mv termux-apps-main/termux-am-library/termux-am-library/ termux-apps-main/termux-app/termux-am-library
    rm -rf termux-apps-main/termux-am-library/
}

# App patches that are skipped:
# - local-termux-gui.patch, disable-termux-x11-signature-check.patch,
#   local-maven.patch: target repos we do not clone or do not need.
# - multi-window.patch: its TerminalView.java hunks have drifted from current
#   upstream termux-app (Nov 2026). Pure UX feature (split-screen); skipped
#   for now, can be re-ported onto current upstream later.
JULIATERM_SKIP_APP_PATCHES="local-termux-gui.patch disable-termux-x11-signature-check.patch local-maven.patch multi-window.patch"
apply_patches_filtered() {
    local srcdir targetdir skiplist patchfile base
    srcdir="$(realpath "$1")"
    targetdir="$(realpath "$2")"
    skiplist="$3"
    pushd "$targetdir"
    find "$srcdir" -type f | sort | while read -r patchfile; do
        base="$(basename "$patchfile")"
        case " $skiplist " in
            *" $base "*) echo "[juliaterm] skipping app patch: $base"; continue ;;
        esac
        echo "[juliaterm] applying app patch: $base"
        patch -p1 < "$patchfile"
    done
    popd
}

# JuliaTerm UI customization: anchored rewrites instead of a static diff.
# Upstream termux-app master drifts within hours, so any hand-written
# unified-diff context is doomed (run #20: hunk #1 FAILED at 245 + a
# malformed colors.xml hunk). Each rewrite anchors on a single stable
# line, is applied with awk/sed, and is verified afterwards; a missing
# anchor fails the build loudly instead of silently skipping.
juliaterm_ui_customize() {
    local act=termux-apps-main/termux-app/app/src/main/java/com/termux/app/TermuxActivity.java
    local colors=termux-apps-main/termux-app/app/src/main/res/values/colors.xml
    local themes=termux-apps-main/termux-app/app/src/main/res/values/themes.xml
    local anchor='getWindow().addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);'
    local insert
    local hits

    if [ "$(grep -c -F "$anchor" "$act" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: fullscreen anchor not found exactly once in TermuxActivity.java (upstream changed?)" >&2
        return 1
    fi

    # Fully qualified android.view.View.* so no import assumptions are needed.
    insert='            // JuliaTerm: lean-back immersive; system bars stay hidden until
            // an edge swipe, then auto-hide again (sticky).
            getWindow().getDecorView().setSystemUiVisibility(
                android.view.View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                | android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                | android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                | android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                | android.view.View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | android.view.View.SYSTEM_UI_FLAG_FULLSCREEN);'

    awk -v ins="$insert" '
        /getWindow\(\)\.addFlags\(WindowManager\.LayoutParams\.FLAG_FULLSCREEN\);/ { print; print ins; next }
        { print }' "$act" > "$act.jt" && mv "$act.jt" "$act"

    grep -q 'SYSTEM_UI_FLAG_IMMERSIVE_STICKY' "$act" || {
        echo "[juliaterm] ERROR: immersive insert did not land in TermuxActivity.java" >&2
        return 1
    }

    # colors.xml is an empty stub upstream; write our known-good content.
    cat > "$colors" <<'EOC'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <!-- JuliaTerm branding: deep aubergine launch/window background. -->
    <color name="juliaterm_launch_background">#FF150E24</color>
    <!-- JuliaTerm phase 2: light text/icons on the aubergine drawer. -->
    <color name="juliaterm_drawer_text">#FFE8E3F3</color>
</resources>
EOC

    # Swap every black window background for the branding color.
    sed -i 's|<item name="android:windowBackground">@color/black</item>|<item name="android:windowBackground">@color/juliaterm_launch_background</item>|g' "$themes"
    grep -q 'juliaterm_launch_background' "$themes" || {
        echo "[juliaterm] ERROR: windowBackground rewrite did not land in themes.xml" >&2
        return 1
    }

    echo "[juliaterm] UI customization applied (immersive fullscreen + launch background)."
}

# JuliaTerm UI phase 2 (v0.3.0): in-app workdir picker button in the
# drawer + dark drawer rebrand. The wrapper side of the feature (bind the
# chosen phone folder to /workdir, cd there) lives in
# packages/juliaterm-scripts and reads files/home/.juliaterm/workdir,
# which the picker writes via Activity.getFilesDir().
# Since v0.3.1 the picker browses all storage volumes (see app-src/).
# v0.3.2: picker volume probing no longer gates on /storage being
# listable (it is not on several devices); and a second drawer button
# "Start notebook" runs 'notebook' in a fresh session and opens the
# Pluto page in the browser when the server is up (JuliaTerm-
# NotebookLauncher). Same discipline as phase 1: every edit pins one
# stable anchor line, verifies it occurs exactly once, applies the
# change, and verifies the result. A drifted anchor fails the build
# loudly.
juliaterm_ui_customize_phase2() {
    local app=termux-apps-main/termux-app
    local act="$app/app/src/main/java/com/termux/app/TermuxActivity.java"
    local layout="$app/app/src/main/res/layout/activity_termux.xml"
    local itemxml="$app/app/src/main/res/layout/item_terminal_sessions_list.xml"
    local themes="$app/app/src/main/res/values/themes.xml"
    local themesnight="$app/app/src/main/res/values-night/themes.xml"
    local insert hits anchor line nextline

    # 1. App classes: shipped whole in this repo (new files need no
    #    diff, so they cannot drift). Copied in BEFORE the name
    #    replacement: their "package com.termux.app" lines and their
    #    directory are migrated with the rest of the tree.
    for juliaterm_class in JuliaTermWorkdirDialog JuliaTermNotebookLauncher; do
        if [ ! -f "$JULIATERM_HOME/app-src/${juliaterm_class}.java" ]; then
            echo "[juliaterm] ERROR: app-src/${juliaterm_class}.java is missing" >&2
            return 1
        fi
        cp "$JULIATERM_HOME/app-src/${juliaterm_class}.java" \
            "$app/app/src/main/java/com/termux/app/"
    done

    # 2. Terminal hook: wire the drawer button where the keyboard toggle
    #    is set up (anchor: the method signature line).
    anchor='private void setToggleKeyboardView() {'
    if [ "$(grep -c -F "$anchor" "$act" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: setToggleKeyboardView anchor not found exactly once in TermuxActivity.java (upstream changed?)" >&2
        return 1
    fi
    insert='        // JuliaTerm: drawer workdir picker button (long-press clears the choice).
        findViewById(R.id.juliaterm_workdir_button).setOnClickListener(v -> {
            JuliaTermWorkdirDialog.show(TermuxActivity.this);
            getDrawer().closeDrawers();
        });
        findViewById(R.id.juliaterm_workdir_button).setOnLongClickListener(v -> {
            JuliaTermWorkdirDialog.clear(TermuxActivity.this);
            return true;
        });
        // JuliaTerm: notebook launcher button - run "notebook" in a fresh
        // session (addNewSession makes it the current one), write the
        // command to the pty, wait for Pluto on localhost:8889, open the
        // browser. If the session cap hit instead, nothing is written.
        findViewById(R.id.juliaterm_notebook_button).setOnClickListener(v -> {
            com.termux.terminal.TerminalSession before = getCurrentSession();
            String beforeHandle = before == null ? null : before.mHandle;
            mTermuxTerminalSessionActivityClient.addNewSession(false, null);
            com.termux.terminal.TerminalSession after = getCurrentSession();
            if (after != null && !java.util.Objects.equals(after.mHandle, beforeHandle)) {
                after.write("notebook" + System.lineSeparator());
                JuliaTermNotebookLauncher.launch(TermuxActivity.this);
            }
            getDrawer().closeDrawers();
        });'
    awk -v ins="$insert" '/private void setToggleKeyboardView\(\) \{/ { print; print ins; next } { print }' "$act" > "$act.jt" && mv "$act.jt" "$act"
    if [ "$(grep -c -F 'JuliaTermWorkdirDialog.show(TermuxActivity.this)' "$act" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: workdir button hook did not land in TermuxActivity.java" >&2
        return 1
    fi
    if [ "$(grep -c -F 'JuliaTermNotebookLauncher.launch(TermuxActivity.this)' "$act" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: notebook button hook did not land in TermuxActivity.java" >&2
        return 1
    fi
    # Guard: awk -v parses escape sequences, so any backslash in the
    # insert text would have been mangled (e.g. a real newline inside a
    # Java string literal). The insert text must stay backslash-free,
    # and this line must have landed as ONE line.
    if [ "$(grep -c -F 'after.write("notebook" + System.lineSeparator());' "$act" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: notebook pty write line did not land intact (backslash gotcha?)" >&2
        return 1
    fi

    # 3. The button itself: a full-width row right under the keyboard /
    #    new-session row of the drawer (i.e. next to the keyboard toggle).
    #    Anchor: the new-session button; verify its row closes next line.
    anchor='android:text="@string/action_new_session" />'
    if [ "$(grep -c -F "$anchor" "$layout" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: new-session button anchor not found exactly once in activity_termux.xml (upstream changed?)" >&2
        return 1
    fi
    line=$(grep -n -F "$anchor" "$layout" | cut -d: -f1)
    nextline=$(sed -n "$((line + 1))p" "$layout")
    case "$nextline" in
        *"</LinearLayout>"*) : ;;
        *) echo "[juliaterm] ERROR: expected the button bar to close on the line after the new-session button" >&2; return 1 ;;
    esac
    insert='                <com.google.android.material.button.MaterialButton
                    android:id="@+id/juliaterm_workdir_button"
                    style="?android:attr/buttonBarButtonStyle"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:text="Select workdir"
                    android:textColor="@color/juliaterm_drawer_text" />
                <com.google.android.material.button.MaterialButton
                    android:id="@+id/juliaterm_notebook_button"
                    style="?android:attr/buttonBarButtonStyle"
                    android:layout_width="match_parent"
                    android:layout_height="wrap_content"
                    android:text="Start notebook"
                    android:textColor="@color/juliaterm_drawer_text" />'
    awk -v ins="$insert" -v at="$((line + 2))" 'NR == at { print ins } { print }' "$layout" > "$layout.jt" && mv "$layout.jt" "$layout"
    if [ "$(grep -c -F 'juliaterm_workdir_button' "$layout" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: workdir button did not land in activity_termux.xml" >&2
        return 1
    fi
    if [ "$(grep -c -F 'juliaterm_notebook_button' "$layout" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: notebook button did not land in activity_termux.xml" >&2
        return 1
    fi

    # 4. Drawer rebrand: aubergine background in BOTH themes, light icon
    #    tint in the light theme, session titles forced to light text.
    anchor='<item name="termuxActivityDrawerBackground">@color/white</item>'
    if [ "$(grep -c -F "$anchor" "$themes" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: light drawer background anchor not found in themes.xml (upstream changed?)" >&2
        return 1
    fi
    portable_sed_i 's|<item name="termuxActivityDrawerBackground">@color/white</item>|<item name="termuxActivityDrawerBackground">@color/juliaterm_launch_background</item>|' "$themes"

    anchor='<item name="termuxActivityDrawerImageTint">@color/black</item>'
    if [ "$(grep -c -F "$anchor" "$themes" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: light drawer image tint anchor not found in themes.xml (upstream changed?)" >&2
        return 1
    fi
    portable_sed_i 's|<item name="termuxActivityDrawerImageTint">@color/black</item>|<item name="termuxActivityDrawerImageTint">@color/juliaterm_drawer_text</item>|' "$themes"

    anchor='<item name="termuxActivityDrawerBackground">@color/black</item>'
    if [ "$(grep -c -F "$anchor" "$themesnight" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: night drawer background anchor not found in values-night/themes.xml (upstream changed?)" >&2
        return 1
    fi
    portable_sed_i 's|<item name="termuxActivityDrawerBackground">@color/black</item>|<item name="termuxActivityDrawerBackground">@color/juliaterm_launch_background</item>|' "$themesnight"
    grep -q 'termuxActivityDrawerBackground">@color/juliaterm_launch_background' "$themes" || {
        echo "[juliaterm] ERROR: light drawer background rewrite did not land" >&2
        return 1
    }
    grep -q 'termuxActivityDrawerBackground">@color/juliaterm_launch_background' "$themesnight" || {
        echo "[juliaterm] ERROR: night drawer background rewrite did not land" >&2
        return 1
    }

    anchor='android:textSize="14sp"'
    if [ "$(grep -c -F "$anchor" "$itemxml" || true)" != "1" ]; then
        echo "[juliaterm] ERROR: session title anchor not found exactly once in item_terminal_sessions_list.xml (upstream changed?)" >&2
        return 1
    fi
    awk '{ if (!done && index($0, "android:textSize=\"14sp\"") > 0) { gsub(/ *\/>/, "", $0); print; print "    android:textColor=\"@color/juliaterm_drawer_text\" />"; done = 1 } else print }' "$itemxml" > "$itemxml.jt" && mv "$itemxml.jt" "$itemxml"
    grep -q 'android:textColor="@color/juliaterm_drawer_text"' "$itemxml" || {
        echo "[juliaterm] ERROR: session title textColor did not land" >&2
        return 1
    }

    echo "[juliaterm] UI phase 2 applied (workdir picker button + dark drawer rebrand)."
}

patch_apps() {
    apply_patches_filtered "f-droid-patches/app-patches" termux-apps-main "$JULIATERM_SKIP_APP_PATCHES"
    # JuliaTerm UI customization, BEFORE the name replacement: phase 2
    # copies its picker class in with a deliberate "package com.termux.app"
    # line so the replacement migrates it with everything else.
    juliaterm_ui_customize
    juliaterm_ui_customize_phase2
    if [[ "$TERMUX_APP__PACKAGE_NAME" == "com.termux" ]]; then
        return
    fi
    replace_termux_name termux-apps-main "$TERMUX_APP__PACKAGE_NAME"
    migrate_termux_folder_tree termux-apps-main "$TERMUX_APP__PACKAGE_NAME"
}

check_names
clean_docker
clean_artifacts
download

# Inject juliaterm-scripts BEFORE the name replacement so its
# /data/data/com.termux shebangs and paths are rewritten automatically.
mkdir -p termux-packages-main/packages/
cp -r "$JULIATERM_HOME/packages/juliaterm-scripts" termux-packages-main/packages/

# Generator patch drift fix: the pinned generator's builder-name-change.patch
# no longer fits current termux-packages (upstream changed
# scripts/free-space.sh; the generator's hunk #1 there was a no-op and is
# dropped in our copy, which is adapted to current upstream context).
cp "$JULIATERM_HOME/patches/builder-name-change.patch" \
    "f-droid-patches/bootstrap-patches/builder-name-change.patch"

patch_bootstraps

# First-run hint + default UI config, appended after the generator bashrc
# patches.
cat >> termux-packages-main/packages/bash/etc-bash.bashrc <<'EOF'

# JuliaTerm: hint until the first successful 'julia' run.
if [ -t 1 ] && [ ! -e "${HOME}/.juliaterm/installed" ]; then
    printf '%s\n' "JuliaTerm: type 'julia' to set up and start the Julia REPL."
    printf '%s\n' "           (first run downloads a Debian proot rootfs and juliaup, ~350 MB)"
fi

# JuliaTerm: plant default app UI config (fullscreen, dark, color scheme) on
# the first interactive shell if the user has none yet. The app reads
# ~/.termux/termux.properties and ~/.termux/colors.properties at activity
# start; restart the app once to apply.
if [ -t 1 ] && [ -d "${PREFIX}/etc/juliaterm" ]; then
    if [ ! -e "${HOME}/.termux/termux.properties" ] || [ ! -e "${HOME}/.termux/colors.properties" ]; then
        mkdir -p "${HOME}/.termux"
        [ -e "${HOME}/.termux/termux.properties" ] || cp "${PREFIX}/etc/juliaterm/termux.properties" "${HOME}/.termux/termux.properties"
        [ -e "${HOME}/.termux/colors.properties" ] || cp "${PREFIX}/etc/juliaterm/colors.properties" "${HOME}/.termux/colors.properties"
        printf '%s\n' "JuliaTerm: wrote default UI config to ~/.termux (fullscreen, dark, Julia colors)."
        printf '%s\n' "           Restart the app once to apply it."
    fi
fi
EOF

patch_apps

# Branding: launcher label "JuliaTerm" instead of the raw package id.
portable_sed_i 's|manifestPlaceholders.TERMUX_APP_NAME = ".*"|manifestPlaceholders.TERMUX_APP_NAME = "JuliaTerm"|' \
    termux-apps-main/termux-app/app/build.gradle

# Branding (v0.4.1): the notification title and other display strings come
# from TermuxConstants.TERMUX_APP_NAME, a hardcoded "Termux" that the name
# replacement turned into the raw package id (the v0.4.0 notification read
# "com.st0n89.juliaterm"). The launcher-label sed above does not cover it.
# Same discipline as everywhere else: anchor, apply, verify; a drifted
# anchor fails the build loudly.
tc_file="$(find termux-apps-main/termux-app/termux-shared -type f -name TermuxConstants.java)"
if [ -z "$tc_file" ]; then
    echo "[juliaterm] ERROR: TermuxConstants.java not found under termux-shared (upstream moved it?)" >&2
    exit 1
fi
if [ "$(grep -c 'String TERMUX_APP_NAME = "' "$tc_file" || true)" != "1" ]; then
    echo "[juliaterm] ERROR: TERMUX_APP_NAME assignment not found exactly once in TermuxConstants.java (upstream changed?)" >&2
    exit 1
fi
portable_sed_i 's|\(String TERMUX_APP_NAME = \)"[^"]*"|\1"JuliaTerm"|' "$tc_file"
if ! grep -q 'String TERMUX_APP_NAME = "JuliaTerm"' "$tc_file"; then
    echo "[juliaterm] ERROR: TERMUX_APP_NAME rewrite did not land in TermuxConstants.java" >&2
    exit 1
fi

# termux-packages' scripts/free-space.sh runs on the HOST at the start of
# build_bootstraps (the generator calls it when CI=true) and deletes
# /opt/hostedtoolcache, /usr/share/java and the temurin apt packages: the JDK
# installed by actions/setup-java is gone by the time build_apps starts
# gradle ("JAVA_HOME is set to an invalid directory", run #14).
# Mirror the JDK into the generator clone (free-space.sh never touches
# /home/runner/work) and restore JAVA_HOME for gradle afterwards.
JULIATERM_JDK_MIRROR="$GENERATOR_HOME/.juliaterm-jdk"
if [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/java" ]; then
    echo "[juliaterm] mirroring JDK ${JAVA_HOME} -> ${JULIATERM_JDK_MIRROR}"
    rm -rf "$JULIATERM_JDK_MIRROR"
    cp -a "$JAVA_HOME" "$JULIATERM_JDK_MIRROR"
fi

build_bootstraps

if [ ! -x "${JAVA_HOME:-}/bin/java" ] && [ -x "$JULIATERM_JDK_MIRROR/bin/java" ]; then
    echo "[juliaterm] JAVA_HOME was removed by free-space.sh; restoring mirrored JDK"
    export JAVA_HOME="$JULIATERM_JDK_MIRROR"
    export PATH="$JAVA_HOME/bin:$PATH"
    echo "[juliaterm] JAVA_HOME=$JAVA_HOME"
fi

move_bootstraps
build_apps
move_apks

echo
echo "[juliaterm] done. Artifacts:"
ls -lah ./*.apk ./*.zip 2>/dev/null || true
