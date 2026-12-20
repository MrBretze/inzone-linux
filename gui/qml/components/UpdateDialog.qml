import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Dialog {
    id: dialog
    required property var app
    objectName: "updateDialog"
    width: Math.min(560, app.width - 24)
    anchors.centerIn: parent
    height: Math.min(implicitHeight, parent.height - 12)
    modal: true
    padding: 16
    readonly property var backend: app.backend
    readonly property string kind: backend.updateKind
    readonly property string published: backend.updatePublished.length >= 10 ? backend.updatePublished.substring(0, 10) : ""
    title: "INZONE " + backend.updateVersion + " is available"
    closePolicy: Popup.CloseOnEscape
    background: Rectangle { radius: 12; color: dialog.app.theme.surface; border.color: dialog.app.theme.controlBorder }
    header: Label {
        leftPadding: 16; rightPadding: 16; topPadding: 16; bottomPadding: 6
        text: dialog.title; color: dialog.app.theme.text; font.pixelSize: 19; font.weight: Font.DemiBold
        textFormat: Text.PlainText; wrapMode: Text.WordWrap
    }

    contentItem: ColumnLayout {
        spacing: 10
        Label {
            objectName: "updateSummary"
            Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
            color: dialog.app.theme.secondaryText
            text: (Qt.application.version ? "You have version " + Qt.application.version + "." : "")
                + (dialog.published ? " Released " + dialog.published + "." : "")
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(notes.implicitHeight + 24, 300)
            radius: 8
            color: dialog.app.theme.background
            border.color: dialog.app.theme.controlBorder
            visible: dialog.backend.updateNotes.length > 0
            ScrollView {
                anchors.fill: parent
                anchors.margins: 12
                clip: true
                contentWidth: availableWidth
                Text {
                    id: notes
                    objectName: "updateNotes"
                    width: parent.width
                    wrapMode: Text.Wrap
                    // The checker strips images and HTML, so the notes load nothing remote.
                    textFormat: Text.MarkdownText
                    text: dialog.backend.updateNotes
                    color: dialog.app.theme.text
                    linkColor: dialog.app.theme.accentText
                    onLinkActivated: function(link) {
                        if (link.indexOf("https://") === 0) Qt.openUrlExternally(link);
                    }
                    Accessible.name: "Release notes"
                }
            }
        }
        Label {
            objectName: "updateHint"
            Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
            font.pixelSize: 12
            color: dialog.app.theme.secondaryText
            text: dialog.kind === "managed"
                ? "Your AppImage manager, such as Gear Lever, downloads this version. Update INZONE there, then open it again: the headset service updates itself."
                : dialog.kind === "bundle"
                ? "Download the new AppImage or archive and open it. It replaces this version and keeps your profiles and audio setup."
                : "Download the package for your distribution and install it like the current one. Your profiles and audio setup are kept."
        }
    }
    footer: Item {
        implicitHeight: 56
        RowLayout {
            anchors.left: parent.left; anchors.leftMargin: 16
            anchors.right: parent.right; anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            ActionButton {
                objectName: "skipUpdateButton"; theme: dialog.app.theme
                text: "Skip this version"
                onClicked: { dialog.backend.skipUpdate(); dialog.close(); }
            }
            Item { Layout.fillWidth: true }
            ActionButton {
                objectName: "laterUpdateButton"; theme: dialog.app.theme
                text: "Later"
                onClicked: dialog.close()
            }
            ActionButton {
                objectName: "downloadUpdateButton"; theme: dialog.app.theme; primary: true
                text: dialog.kind === "managed" ? "View release" : "Download"
                onClicked: {
                    if (dialog.backend.updateURL.indexOf("https://github.com/") === 0)
                        Qt.openUrlExternally(dialog.backend.updateURL);
                    dialog.close();
                }
            }
        }
    }
}
