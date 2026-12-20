import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Dialog {
    id: dialog
    required property var app
    objectName: "installDialog"
    width: Math.min(520, app.width - 24)
    anchors.centerIn: parent
    height: Math.min(implicitHeight, parent.height - 12)
    modal: true
    padding: 16
    readonly property string stage: app.backend.bundleStage
    readonly property bool running: stage === "running"
    readonly property bool updating: stage === "update" || (stage === "error" && wasUpdate)
    readonly property bool managed: app.backend.bundleManaged
    property bool wasUpdate: false
    title: stage === "done" ? "INZONE is installed"
        : updating ? "Update INZONE " + app.backend.bundleVersion : "Install INZONE on this computer"
    closePolicy: running ? Popup.NoAutoClose : Popup.CloseOnEscape
    background: Rectangle { radius: 12; color: dialog.app.theme.surface; border.color: dialog.app.theme.controlBorder }
    header: Label {
        leftPadding: 16; rightPadding: 16; topPadding: 16; bottomPadding: 6
        text: dialog.title; color: dialog.app.theme.text; font.pixelSize: 19; font.weight: Font.DemiBold
        textFormat: Text.PlainText; wrapMode: Text.WordWrap
    }
    onStageChanged: if (stage === "update") wasUpdate = true
    Component.onCompleted: wasUpdate = stage === "update"

    contentItem: ColumnLayout {
        spacing: 10
        Label {
            Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
            visible: dialog.stage !== "done"
            text: dialog.updating
                ? "A different version of INZONE is installed for your user. Replace it with this one? Your profiles and audio setup are kept."
                : dialog.managed
                ? "Your AppImage manager keeps this AppImage in the applications menu and up to date. Install the headset service for your user so it starts automatically."
                : "INZONE is running from a portable copy. Install it for your user to add it to the applications menu and start the headset service automatically."
        }
        Label {
            Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
            visible: dialog.stage !== "done"
            color: dialog.app.theme.secondaryText; font.pixelSize: 12
            text: "Files go to your home folder; no administrator password is needed. Desktop audio restarts once, so sound may pause for a moment."
        }
        Label {
            Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
            visible: dialog.stage === "done"
            text: dialog.app.backend.bundleDetail + (dialog.wasUpdate ? "" : " Next, set up the headset audio from INZONE Hub.")
        }
        ProgressBar { Layout.fillWidth: true; indeterminate: true; visible: dialog.running }
        Label {
            objectName: "installStatus"
            Layout.fillWidth: true; wrapMode: Text.WrapAnywhere; textFormat: Text.PlainText
            visible: text.length > 0
            text: dialog.running ? "Installing…" : dialog.stage === "error" ? dialog.app.backend.bundleDetail : ""
            color: dialog.stage === "error" ? dialog.app.theme.danger : dialog.app.theme.text
            Accessible.role: Accessible.StatusBar
        }
    }
    footer: Item {
        implicitHeight: 56
        RowLayout {
            anchors.right: parent.right; anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            ActionButton {
                objectName: "dismissInstallButton"; theme: dialog.app.theme
                text: dialog.stage === "done" ? "Close" : "Not now"
                visible: !(dialog.stage === "done" && dialog.managed && !dialog.wasUpdate)
                enabled: !dialog.running; onClicked: dialog.close()
            }
            ActionButton {
                objectName: "startInstallButton"; theme: dialog.app.theme; primary: true
                visible: dialog.stage !== "done"
                text: dialog.stage === "error" ? "Retry" : dialog.updating ? "Update" : "Install"
                enabled: !dialog.running && !dialog.app.backend.busy && dialog.app.backend.setupStage !== "running"
                onClicked: dialog.app.backend.installBundle()
            }
            ActionButton {
                objectName: "openInstalledButton"; theme: dialog.app.theme; primary: true
                visible: dialog.stage === "done" && !dialog.managed
                text: "Open installed INZONE"
                onClicked: { if (dialog.app.backend.launchInstalled()) Qt.quit(); }
            }
            ActionButton {
                objectName: "setupAfterInstallButton"; theme: dialog.app.theme; primary: true
                // A managed AppImage stays the application: continue here instead of opening the installed copy.
                visible: dialog.stage === "done" && dialog.managed && !dialog.wasUpdate
                text: "Set up headset"
                onClicked: { dialog.close(); dialog.app.openSetup(); }
            }
        }
    }
}
