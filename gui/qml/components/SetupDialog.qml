import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Dialog {
    id: dialog
    required property var app
    objectName: "setupDialog"
    width: Math.min(540, app.width - 24)
    anchors.centerIn: parent
    height: Math.min(implicitHeight, parent.height - 12)
    modal: true
    title: "Set up from INZONE Hub"
    padding: 16
    readonly property bool running: app.backend.setupStage === "running" || app.backend.systemRepairStage === "running"
    property string pendingPath: ""
    component DialogHeading: Label {
        leftPadding: 16; rightPadding: 16; topPadding: 16; bottomPadding: 6
        color: dialog.app.theme.text; font.pixelSize: 19; font.weight: Font.DemiBold
        textFormat: Text.PlainText; wrapMode: Text.WordWrap
    }
    header: DialogHeading { text: dialog.title }
    onOpened: { pathInput.forceActiveFocus(); app.backend.checkSystemFiles(); }
    closePolicy: running ? Popup.NoAutoClose : Popup.CloseOnEscape
    background: Rectangle { radius: 12; color: dialog.app.theme.surface; border.color: dialog.app.theme.controlBorder }

    Connections {
        target: dialog.app.backend
        function onSetupStageChanged() {
            if (dialog.app.backend.setupStage === "confirm" && dialog.visible) confirmation.open();
        }
    }
    contentItem: ScrollView {
        id: formScroll
        objectName: "setupFormScroll"
        implicitHeight: form.implicitHeight
        contentWidth: availableWidth
        clip: true
        WheelScroller { flickable: formScroll.contentItem; scrollBar: formScroll.ScrollBar.vertical }
        ColumnLayout {
            id: form
            width: formScroll.availableWidth
            spacing: 10
            Label {
                Layout.fillWidth: true; textFormat: Text.PlainText; wrapMode: Text.WordWrap
                visible: text.length > 0
                text: dialog.app.backend.systemRepairStage === "running" ? "Waiting for administrator authentication and system file repair…" : dialog.app.backend.systemRepairDetail
                Accessible.role: Accessible.StatusBar
            }
            ActionButton {
                objectName: "repairSystemFilesButton"; theme: dialog.app.theme; text: "Repair system files…"
                visible: dialog.app.backend.systemRepairStage === "required"
                enabled: !dialog.running && !dialog.app.backend.busy
                onClicked: dialog.app.backend.repairSystemFiles()
            }
            Label {
                Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
                text: "Setup looks for a verified INZONE Hub installer in Downloads and the setup cache. If none is found, it downloads the supported version from Sony."
            }
            Label { text: "Installer (.exe, optional)"; textFormat: Text.PlainText }
            RowLayout {
                Layout.fillWidth: true
                TextField {
                    id: pathInput
                    objectName: "installerPath"
                    Layout.fillWidth: true; enabled: !dialog.running
                    placeholderText: "Find automatically, or drop an installer here"
                    selectByMouse: true; Accessible.name: "INZONE Hub installer path"
                    DropArea {
                        anchors.fill: parent
                        onDropped: function(drop) {
                            if (drop.hasUrls && drop.urls.length === 1) {
                                pathInput.text = drop.urls[0].toString();
                                drop.acceptProposedAction();
                            }
                        }
                    }
                }
                ActionButton {
                    objectName: "browseInstallerButton"; theme: dialog.app.theme; text: "Browse…"; enabled: !dialog.running
                    onClicked: { browser.navigate(""); browser.open(); }
                }
            }
            Label {
                Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
                color: dialog.app.theme.secondaryText; font.pixelSize: 12
                text: "Requires 7-Zip and .NET 10. On first use, setup can download the pinned ILSpy tool from NuGet."
            }
            ProgressBar { Layout.fillWidth: true; indeterminate: true; visible: dialog.running }
            ScrollView {
                id: statusView
                objectName: "setupStatusView"
                Layout.fillWidth: true
                Layout.minimumHeight: 0
                Layout.maximumHeight: 64
                Layout.preferredHeight: Math.min(statusLabel.implicitHeight, 64)
                visible: statusLabel.text.length > 0
                contentWidth: availableWidth
                WheelScroller { flickable: statusView.contentItem; scrollBar: statusView.ScrollBar.vertical }
                clip: true
                Label {
                    id: statusLabel
                    objectName: "setupStatus"
                    width: statusView.availableWidth; wrapMode: Text.WrapAnywhere; textFormat: Text.PlainText
                    text: dialog.app.backend.setupStage === "running" ? "Finding the installer and preparing audio assets…" : dialog.app.backend.setupDetail
                    color: dialog.app.backend.setupStage === "error" ? dialog.app.theme.danger : dialog.app.theme.text
                    Accessible.role: Accessible.StatusBar
                }
            }
        }
    }
    footer: Item {
        implicitHeight: 56
        RowLayout {
            anchors.right: parent.right; anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            ActionButton { theme: dialog.app.theme; text: "Close"; enabled: !dialog.running; onClicked: dialog.close() }
            ActionButton {
                objectName: "startSetupButton"; theme: dialog.app.theme; primary: true; text: "Set up"
                enabled: !dialog.running && !dialog.app.backend.busy
                onClicked: {
                    dialog.pendingPath = pathInput.text.trim().length ? pathInput.text : "";
                    dialog.app.backend.startSetup(dialog.pendingPath, false);
                }
            }
        }
    }
    Dialog {
        id: confirmation
        objectName: "confirmSetupDialog"
        parent: dialog.parent
        width: Math.min(440, dialog.app.width - 32)
        anchors.centerIn: parent
        modal: true
        title: "Force update existing setup?"
        header: DialogHeading { text: confirmation.title }
        closePolicy: Popup.CloseOnEscape
        background: Rectangle { radius: 12; color: dialog.app.theme.surface; border.color: dialog.app.theme.controlBorder }
        onOpened: cancelUpdate.forceActiveFocus()
        onRejected: dialog.app.backend.dismissSetupConfirmation()
        contentItem: ColumnLayout {
            spacing: 16
            Label {
                Layout.fillWidth: true; wrapMode: Text.WordWrap; textFormat: Text.PlainText
                text: "Setup found an existing installation. Replace its audio assets and refresh the managed configuration using the INZONE Hub installer? Your saved sound profiles are kept."
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                ActionButton { id: cancelUpdate; objectName: "cancelSetupUpdate"; theme: dialog.app.theme; text: "Cancel"; onClicked: confirmation.reject() }
                ActionButton {
                    objectName: "forceSetupButton"; theme: dialog.app.theme; primary: true; text: "Force update"
                    onClicked: { confirmation.accept(); dialog.app.backend.startSetup(dialog.pendingPath, true); }
                }
            }
        }
    }
    Dialog {
        id: browser
        objectName: "installerBrowser"
        parent: dialog.parent
        width: Math.min(520, dialog.app.width - 24)
        height: Math.min(450, dialog.app.usableDialogHeight - 16)
        anchors.centerIn: parent
        modal: true; title: "Choose an INZONE Hub installer"
        header: DialogHeading { text: browser.title }
        background: Rectangle { radius: 12; color: dialog.app.theme.surface; border.color: dialog.app.theme.controlBorder }
        property var listing: ({})
        function navigate(directory) {
            listing = JSON.parse(dialog.app.backend.installerDirectory(directory));
            files.currentIndex = listing.entries.length ? 0 : -1;
            files.positionViewAtBeginning();
        }
        function choose(entry) {
            if (entry.directory) { navigate(entry.path); return; }
            pathInput.text = entry.path;
            close();
        }
        standardButtons: Dialog.Cancel
        onOpened: files.forceActiveFocus()
        contentItem: ColumnLayout {
            RowLayout {
                ActionButton {
                    text: "Up"; theme: dialog.app.theme; enabled: browser.listing.path !== browser.listing.parent
                    onClicked: browser.navigate(browser.listing.parent)
                }
                Label {
                    text: browser.listing.path || ""; textFormat: Text.PlainText; elide: Text.ElideMiddle
                    Layout.fillWidth: true; Accessible.name: "Current folder " + text
                }
            }
            ListView {
                id: files
                objectName: "installerFiles"
                Layout.fillWidth: true; Layout.fillHeight: true; clip: true
                model: browser.listing.entries || []
                keyNavigationEnabled: true
                Keys.onReturnPressed: { if (currentIndex >= 0) browser.choose(model[currentIndex]); }
                Keys.onEnterPressed: { if (currentIndex >= 0) browser.choose(model[currentIndex]); }
                ScrollBar.vertical: ScrollBar {}
                WheelScroller { flickable: files }
                delegate: ItemDelegate {
                    required property var modelData
                    required property int index
                    width: ListView.view.width; height: 36
                    highlighted: files.currentIndex === index
                    Accessible.name: (modelData.directory ? "Folder " : "Installer ") + modelData.name
                    contentItem: RowLayout {
                        LineIcon { kind: modelData.directory ? "folder" : "file"; strokeColor: dialog.app.theme.accentText; Layout.preferredWidth: 18; Layout.preferredHeight: 18 }
                        Label { Layout.fillWidth: true; text: modelData.name; textFormat: Text.PlainText; elide: Text.ElideRight }
                    }
                    onClicked: browser.choose(modelData)
                }
            }
            Label {
                Layout.fillWidth: true; visible: !files.count; wrapMode: Text.WordWrap; textFormat: Text.PlainText
                text: browser.listing.error || "No folders or EXE files in this folder."
            }
        }
    }
}
