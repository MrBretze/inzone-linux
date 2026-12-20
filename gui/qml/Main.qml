import QtQuick
import QtQuick.Window
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Inzone.Desktop 1.0
import "components"

ApplicationWindow {
    id: window
    required property QtObject backend
    width: Math.min(1180, Screen.width)
    height: Math.min(840, Screen.height)
    minimumWidth: 640
    minimumHeight: 360
    visible: true
    title: "INZONE — Headset control"
    font.pixelSize: 14
    color: desktopTransparency ? "transparent" : theme.background

    property string appearanceMode: "system"
    property bool darkMode: appearanceMode === "system" ? Qt.styleHints.colorScheme === Qt.Dark : appearanceMode === "dark"
    property bool highContrast: Qt.styleHints.accessibility.contrastPreference === Qt.HighContrast
    property bool reduceTransparency: false
    readonly property bool desktopTransparency: Qt.platform.pluginName.startsWith("wayland")
        && navigation.GraphicsInfo.shaderType === GraphicsInfo.RhiShader && !highContrast && !reduceTransparency
    WindowBlur { enabled: window.desktopTransparency }

    readonly property bool compactNavigation: width < 900
    readonly property int pageMargin: width < 900 ? 16 : 32
    readonly property real usableDialogHeight: Qt.inputMethod.visible && Qt.inputMethod.keyboardRectangle.height > 0
        ? Math.min(height, Qt.inputMethod.keyboardRectangle.y) : height
    readonly property real keyboardInset: Math.max(0, height - usableDialogHeight)
    property int currentPage: 0
    readonly property bool showingAbout: currentPage === 4
    readonly property bool showingControls: currentPage < 4
    property string selectedProfileId: ""
    property var state: parseState(backend.stateJSON)
    readonly property var profiles: state.profiles || []
    readonly property var selectedProfile: profiles.find(function(profile) { return profile.id === selectedProfileId; }) || null
    readonly property var options: selectedProfile ? selectedProfile.options : {}
    readonly property var device: state.device || {}
    readonly property var deviceFields: device.fields || {}
    readonly property var hostLevels: state.host_levels || {}
    readonly property bool canChange: backend.connected && !backend.busy && backend.setupStage !== "running"
        && backend.bundleStage !== "running"
    readonly property bool canChangeDevice: canChange && device.connected === true
    readonly property var pages: [
        {title: "Sound", icon: "sound"},
        {title: "Microphone", icon: "microphone"},
        {title: "Headset", icon: "headset"},
        {title: "App profiles", icon: "apps"},
        {title: "About", icon: "info"},
        {title: "Settings", icon: "settings"}
    ]
    readonly property ControlTheme theme: ControlTheme { dark: window.darkMode; highContrast: window.highContrast }
    palette.window: theme.background
    palette.windowText: theme.text
    palette.base: theme.surface
    palette.alternateBase: theme.sidebar
    palette.text: theme.text
    palette.button: theme.control
    palette.buttonText: theme.text
    palette.highlight: theme.accent
    palette.highlightedText: theme.accentForeground
    palette.mid: theme.controlBorder
    palette.light: theme.border
    palette.dark: theme.border

    function parseState(text) {
        try {
            var result = JSON.parse(text || "{}");
            return result && typeof result === "object" && !Array.isArray(result) ? result : {};
        }
        catch (error) { return {}; }
    }
    function invoke(method, first, second, value) {
        if (canChange) backend.invoke(method, first || "", second || "", value || 0);
    }
    function changeOption(name, value) {
        if (!selectedProfile) return;
        var changes = {};
        changes[name] = value;
        invoke("SetProfileOptions", selectedProfileId, JSON.stringify(changes), 0);
    }
    function profileName(identifier) {
        var profile = profiles.find(function(value) { return value.id === identifier; });
        return profile ? profile.name : identifier || "No active profile";
    }
    function fields(names) {
        return (state.device_fields || []).filter(function(field) { return names.indexOf(field.name) >= 0; });
    }
    function openProfileDialog(rename) {
        profileDialog.rename = rename;
        profileNameField.text = rename && selectedProfile ? selectedProfile.name : "";
        profileDialog.open();
        profileNameField.forceActiveFocus();
    }
    function synchronizeSelection() {
        var entries = state.profiles || [];
        if (!entries.some(function(profile) { return profile.id === selectedProfileId; })) {
            selectedProfileId = window.state.active_profile || (entries.length ? entries[0].id : "");
        }
    }
    function revealFocusedControl() {
        var focused = activeFocusItem;
        var viewport = contentScroll.contentItem;
        if (!focused || !viewport) return;
        var ancestor = focused;
        while (ancestor && ancestor !== viewport) ancestor = ancestor.parent;
        if (!ancestor) return;
        var position = focused.mapToItem(viewport, 0, 0);
        var availableHeight = viewport.height;
        var keyboard = Qt.inputMethod.keyboardRectangle;
        if (Qt.inputMethod.visible && keyboard.height > 0) {
            var viewportPosition = viewport.mapToItem(window.contentItem, 0, 0);
            availableHeight = Math.max(0, Math.min(availableHeight, keyboard.y - viewportPosition.y));
        }
        var target = viewport.contentY;
        if (position.y < toolbar.height + 8) target += position.y - toolbar.height - 8;
        else if (position.y + focused.height > availableHeight - 8) {
            target += position.y + focused.height - availableHeight + 8;
        }
        viewport.contentY = Math.max(0, Math.min(target, Math.max(0, viewport.contentHeight - viewport.height)));
    }
    onActiveFocusItemChanged: Qt.callLater(revealFocusedControl)
    onHeightChanged: Qt.callLater(revealFocusedControl)
    Connections {
        target: Qt.inputMethod
        function onKeyboardRectangleChanged() { Qt.callLater(window.revealFocusedControl); }
        function onVisibleChanged() { Qt.callLater(window.revealFocusedControl); }
    }
    onStateChanged: Qt.callLater(synchronizeSelection)
    onCurrentPageChanged: Qt.callLater(function() {
        contentScroll.contentItem.contentY = 0;
        revealFocusedControl();
    })
    Component.onCompleted: {
        synchronizeSelection();
        backend.refresh();
        if (!offerInstallation() && backend.openSetupOnStart) setupDialog.open();
    }
    function openSetup() { setupDialog.open(); }
    function offerInstallation() {
        if (backend.bundleStage !== "available" && backend.bundleStage !== "update") return false;
        installDialog.open();
        return true;
    }
    Connections {
        target: window.backend
        function onBundleStageChanged() { if (!installDialog.visible) window.offerInstallation(); }
        function onUpdateStageChanged() {
            window.updatePending = window.backend.updateStage === "available";
            window.offerUpdate();
        }
    }
    // A newer release waits until no other dialog is open, then shows once per check.
    property bool updatePending: false
    function offerUpdate() {
        if (!updatePending || installDialog.visible || setupDialog.visible || profileDialog.visible
            || deleteDialog.visible || updateDialog.visible) return;
        updatePending = false;
        updateDialog.open();
    }
    Timer { interval: 100; repeat: true; running: true; onTriggered: backend.poll() }
    Timer { interval: 5000; repeat: true; running: true; onTriggered: { if (!backend.busy) backend.refresh(); } }
    Shortcut { sequence: "Ctrl+R"; onActivated: { if (!backend.busy) backend.refresh(); } }
    Shortcut { sequence: "Ctrl+1"; onActivated: currentPage = 0 }
    Shortcut { sequence: "Ctrl+2"; onActivated: currentPage = 1 }
    Shortcut { sequence: "Ctrl+3"; onActivated: currentPage = 2 }
    Shortcut { sequence: "Ctrl+4"; onActivated: currentPage = 3 }
    Shortcut { sequence: "Ctrl+5"; onActivated: currentPage = 4 }
    Shortcut { sequence: "Ctrl+6"; onActivated: currentPage = 5 }
    Shortcut { sequence: "Ctrl+,"; onActivated: currentPage = 5 }

    component NavigationButton: Button {
        required property int pageIndex
        readonly property var page: window.pages[pageIndex]
        objectName: "navigation" + pageIndex
        Layout.fillWidth: true
        implicitHeight: window.height < 440 ? 36 : 44
        checkable: true
        checked: window.currentPage === pageIndex
        Accessible.name: page.title
        ToolTip.text: page.title
        ToolTip.visible: window.compactNavigation && hovered
        onClicked: window.currentPage = pageIndex
        contentItem: RowLayout {
            spacing: 12
            LineIcon { kind: page.icon; strokeColor: parent.parent.checked ? theme.accentText : theme.secondaryText; Layout.leftMargin: 9 }
            Text { textFormat: Text.PlainText; visible: !window.compactNavigation; text: page.title; color: theme.text; font.pixelSize: 14; font.weight: window.currentPage === pageIndex ? Font.DemiBold : Font.Normal; Layout.fillWidth: true }
        }
        background: Rectangle {
            radius: 8
            color: parent.checked ? theme.accentSurface : parent.hovered ? theme.hover : "transparent"
            border.width: parent.visualFocus ? 2 : 0
            border.color: theme.focus
            Rectangle { visible: window.currentPage === pageIndex; width: 3; height: 18; radius: 2; color: theme.accentText; anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter }
        }
    }

    RowLayout {
        objectName: "guiRoot"
        anchors.fill: parent
        spacing: 0
        Rectangle {
            id: navigation
            objectName: "navigationRail"
            Layout.preferredWidth: window.compactNavigation ? 72 : 216
            Layout.fillHeight: true
            color: window.desktopTransparency ? theme.navigationGlass : theme.sidebar
            Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: theme.border }
            ColumnLayout {
                anchors.fill: parent
                anchors.margins: window.compactNavigation ? 8 : 16
                spacing: 8
                RowLayout {
                    Layout.topMargin: window.compactNavigation ? 0 : 16
                    Layout.bottomMargin: window.compactNavigation ? 2 : 22
                    Layout.leftMargin: window.compactNavigation ? 10 : 8
                    spacing: 10
                    Rectangle {
                        implicitWidth: 36; implicitHeight: 36; radius: 10; color: theme.accent
                        LineIcon { anchors.centerIn: parent; width: 24; height: 24; kind: "headset"; strokeColor: theme.accentForeground }
                    }
                    Text { textFormat: Text.PlainText; visible: !window.compactNavigation; text: "INZONE"; color: theme.text; font.pixelSize: 22; font.weight: Font.DemiBold; font.letterSpacing: 1.5 }
                }
                Repeater {
                    model: window.pages.length - 1
                    delegate: NavigationButton {
                        required property int index
                        pageIndex: index
                    }
                }
                Item { Layout.fillHeight: true }
                NavigationButton { pageIndex: window.pages.length - 1 }
                Rectangle { Layout.fillWidth: true; implicitHeight: 1; color: theme.border }
                RowLayout {
                    Layout.leftMargin: window.compactNavigation ? 23 : 12
                    Layout.bottomMargin: 8
                    spacing: 8
                    Rectangle { implicitWidth: 7; implicitHeight: 7; radius: 4; color: backend.connected ? theme.success : theme.disabledText }
                    Text { textFormat: Text.PlainText; visible: !window.compactNavigation; text: backend.connected ? "Service connected" : "Service unavailable"; color: window.desktopTransparency ? theme.glassSecondaryText : theme.secondaryText; font.pixelSize: 12 }
                }
            }
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Rectangle {
                objectName: "workspaceBackground"
                anchors.fill: parent
                color: window.desktopTransparency ? theme.workspaceGlass : theme.background
            }
            Item {
                id: workspaceScene
                anchors.fill: parent
                ScrollView {
                    id: contentScroll
                    objectName: "contentScroll"
                    anchors.fill: parent
                    clip: true
                    contentWidth: availableWidth
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                    ColumnLayout {
                        width: contentScroll.availableWidth - window.pageMargin * 2
                        x: window.pageMargin
                        spacing: 16
                        Item { Layout.preferredHeight: toolbar.height }
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: connectionLabel.implicitHeight + 32
                            objectName: "connectionWarning"
                            visible: !backend.connected && window.showingControls
                            radius: 6; color: theme.errorSurface; border.color: theme.border
                            Text { textFormat: Text.PlainText; id: connectionLabel; anchors.fill: parent; anchors.margins: 16; text: "The INZONE service is unavailable. Start the user service, then select Refresh."; color: theme.danger; font.pixelSize: 13; wrapMode: Text.WordWrap }
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: messageLayout.implicitHeight + 24
                            visible: window.showingControls && (backend.errorMessage.length > 0 || backend.notice.length > 0)
                            radius: 6; color: backend.errorMessage.length ? theme.errorSurface : theme.accentSurface; border.color: theme.border
                            RowLayout {
                                id: messageLayout
                                anchors.fill: parent; anchors.margins: 12
                                Text { textFormat: Text.PlainText; text: backend.errorMessage || backend.notice; color: backend.errorMessage.length ? theme.danger : theme.text; font.pixelSize: 13; Layout.fillWidth: true; wrapMode: Text.WrapAnywhere; Accessible.role: Accessible.AlertMessage }
                                ActionButton { theme: window.theme; text: "Dismiss"; subtle: true; onClicked: backend.dismissMessage() }
                            }
                        }
                        HeadsetSummary { app: window; visible: window.showingControls; Layout.fillWidth: true }
                        Text { textFormat: Text.PlainText; text: window.state.device_error || ""; visible: text.length > 0 && currentPage < 3; Layout.fillWidth: true; color: theme.secondaryText; font.pixelSize: 12; wrapMode: Text.WordWrap }
                        Text { textFormat: Text.PlainText; text: window.state.audio_error || ""; visible: text.length > 0 && currentPage < 2; Layout.fillWidth: true; color: theme.danger; font.pixelSize: 12; wrapMode: Text.WordWrap }
                        Text { textFormat: Text.PlainText; text: window.state.profile_error || ""; visible: text.length > 0 && currentPage < 2; Layout.fillWidth: true; color: theme.danger; font.pixelSize: 12; wrapMode: Text.WordWrap }
                        SoundPage { app: window; Layout.fillWidth: true; visible: currentPage === 0 }
                        MicrophonePage { app: window; Layout.fillWidth: true; visible: currentPage === 1 }
                        HeadsetPage { app: window; Layout.fillWidth: true; visible: currentPage === 2 }
                        ApplicationsPage { app: window; Layout.fillWidth: true; visible: currentPage === 3 }
                        AboutPage { app: window; Layout.fillWidth: true; visible: window.showingAbout }
                        SettingsPage {
                            app: window
                            Layout.fillWidth: true
                            visible: window.currentPage === 5
                            onSetupRequested: setupDialog.open()
                            onInstallRequested: installDialog.open()
                            onUpdateRequested: updateDialog.open()
                        }
                        Item { Layout.preferredHeight: 16 + window.keyboardInset }
                    }
                }
            }
            Item {
                id: toolbar
                anchors { top: parent.top; left: parent.left; right: parent.right }
                height: window.compactNavigation ? 58 : 72
                AcrylicSurface {
                    objectName: "headerMaterial"
                    anchors.fill: parent
                    theme: window.theme
                    sourceItem: workspaceScene
                    sourceRect: Qt.rect(0, 0, width, height)
                    reduceTransparency: window.reduceTransparency
                    translucentBacking: window.desktopTransparency
                }
                MouseArea { anchors.fill: parent }
                RowLayout {
                    objectName: "headerRow"
                    anchors.fill: parent
                    anchors.leftMargin: window.pageMargin
                    anchors.rightMargin: window.pageMargin
                    spacing: 8
                    Text {
                        objectName: "headerTitle"
                        textFormat: Text.PlainText; text: window.pages[window.currentPage].title
                        color: theme.text; font.pixelSize: window.compactNavigation ? 23 : 28; font.weight: Font.DemiBold
                        Layout.fillWidth: true
                    }
                    ActionButton {
                        objectName: "refreshButton"
                        theme: window.theme; text: "Refresh"; iconKind: "refresh"
                        iconOnly: window.compactNavigation
                        visible: window.showingControls; enabled: !backend.busy; onClicked: backend.refresh()
                        ToolTip.text: "Refresh status (Ctrl+R)"
                    }
                }
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: theme.border }
                ProgressBar { anchors.bottom: parent.bottom; width: parent.width; height: 3; indeterminate: true; visible: backend.busy && window.showingControls }
            }
        }
    }

    SetupDialog { id: setupDialog; app: window; parent: dialogArea; onClosed: window.offerUpdate() }
    InstallDialog { id: installDialog; app: window; parent: dialogArea; onClosed: window.offerUpdate() }
    UpdateDialog { id: updateDialog; app: window; parent: dialogArea }

    Item {
        id: dialogArea
        parent: Overlay.overlay
        width: parent ? parent.width : window.width
        height: window.usableDialogHeight
    }
    Dialog {
        id: profileDialog
        background: Rectangle { radius: 12; color: theme.surface; border.color: theme.controlBorder }
        objectName: "profileDialog"
        property bool rename: false
        parent: dialogArea
        anchors.centerIn: parent
        width: Math.min(420, parent.width - 32)
        title: rename ? "Rename profile" : "Create profile"
        modal: true
        standardButtons: Dialog.Save | Dialog.Cancel
        onOpened: {
            standardButton(Dialog.Save).enabled = Qt.binding(function() { return profileNameField.text.trim().length > 0; });
            profileNameField.forceActiveFocus();
        }
        onAccepted: {
            Qt.inputMethod.commit();
            window.invoke(rename ? "RenameProfile" : "CreateProfile", rename ? window.selectedProfileId : profileNameField.text.trim(), rename ? profileNameField.text.trim() : window.selectedProfileId, 0);
        }
        ColumnLayout {
            anchors.fill: parent
            spacing: 12
            Label { textFormat: Text.PlainText; text: "Profile name" }
            TextField { id: profileNameField; objectName: "profileNameField"; Layout.fillWidth: true; maximumLength: 80; selectByMouse: true; Accessible.name: "Profile name"
                Keys.onReturnPressed: function(event) { event.accepted = inputMethodComposing; }
                Keys.onEnterPressed: function(event) { event.accepted = inputMethodComposing; } }
            Label { textFormat: Text.PlainText; visible: !profileDialog.rename; text: "Based on " + window.profileName(window.selectedProfileId); color: theme.secondaryText; wrapMode: Text.WordWrap; Layout.fillWidth: true }
        }
    }
    Dialog {
        id: deleteDialog
        background: Rectangle { radius: 12; color: theme.surface; border.color: theme.controlBorder }
        objectName: "deleteProfileDialog"
        parent: dialogArea
        anchors.centerIn: parent
        width: Math.min(420, parent.width - 32)
        title: "Delete profile"
        modal: true
        standardButtons: Dialog.Yes | Dialog.Cancel
        onAccepted: window.invoke("DeleteProfile", selectedProfileId, "", 0)
        contentItem: Label { textFormat: Text.PlainText; text: "Delete “" + window.profileName(window.selectedProfileId) + "”? This removes its saved settings."; wrapMode: Text.WordWrap }
    }
    function confirmDeleteProfile() { deleteDialog.open(); }
}
