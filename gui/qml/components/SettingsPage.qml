import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: page
    objectName: "settingsPage"
    required property var app
    signal setupRequested()
    signal installRequested()
    signal updateRequested()
    spacing: 16

    Surface {
        objectName: "installSection"
        theme: page.app.theme
        Layout.fillWidth: true
        visible: ["available", "update", "running", "error", "done"].indexOf(page.app.backend.bundleStage) >= 0
        contentItem: RowLayout {
            spacing: 24
            SectionHeading {
                theme: page.app.theme
                title: "Installation"
                description: page.app.backend.bundleStage === "done"
                    ? "INZONE is installed for your user."
                    : "This portable copy of INZONE " + page.app.backend.bundleVersion + " is not installed for your user yet."
                Layout.fillWidth: true
            }
            ActionButton {
                objectName: "installButton"
                theme: page.app.theme
                text: page.app.backend.bundleStage === "update" ? "Update…" : "Install…"
                visible: page.app.backend.bundleStage !== "done"
                onClicked: page.installRequested()
            }
        }
    }

    Surface {
        theme: page.app.theme
        Layout.fillWidth: true
        contentItem: RowLayout {
            spacing: 24
            SectionHeading {
                theme: page.app.theme
                title: "Headset setup"
                description: "Install or update the audio filters from INZONE Hub. Your saved profiles are kept."
                Layout.fillWidth: true
            }
            ActionButton {
                objectName: "setupButton"
                theme: page.app.theme
                text: "Set up headset"
                iconKind: "folder"
                primary: true
                onClicked: page.setupRequested()
            }
        }
    }

    Surface {
        objectName: "updatesSection"
        theme: page.app.theme
        Layout.fillWidth: true
        // Builds without a release repository never check, so the section stays hidden.
        visible: page.app.backend.updateStage !== "unavailable"
        contentItem: ColumnLayout {
            spacing: 18
            RowLayout {
                spacing: 24
                Layout.fillWidth: true
                SectionHeading {
                    objectName: "updateStatus"
                    theme: page.app.theme
                    title: "Updates"
                    description: {
                        const backend = page.app.backend;
                        switch (backend.updateStage) {
                        case "checking": return "Looking for a newer release…";
                        case "available": case "skipped": return "INZONE " + backend.updateVersion + " is available.";
                        case "current": return "INZONE is up to date.";
                        case "error": return backend.updateDetail;
                        default: return "Check GitHub for a newer release of INZONE.";
                        }
                    }
                    Layout.fillWidth: true
                }
                ActionButton {
                    objectName: "showUpdateButton"
                    theme: page.app.theme
                    text: "What's new…"
                    visible: ["available", "skipped"].indexOf(page.app.backend.updateStage) >= 0
                    onClicked: page.updateRequested()
                }
                ActionButton {
                    objectName: "checkUpdatesButton"
                    theme: page.app.theme
                    text: "Check now"
                    enabled: page.app.backend.updateStage !== "checking"
                    onClicked: page.app.backend.checkForUpdates()
                }
            }
            SettingRow {
                theme: page.app.theme
                title: "Check when INZONE starts"
                description: "Show the release notes when a newer version is published."
                Layout.fillWidth: true
                VerifiedSwitch {
                    objectName: "automaticUpdatesAction"
                    theme: page.app.theme
                    backend: page.app.backend
                    Accessible.name: "Check for updates when INZONE starts"
                    reportedChecked: page.app.backend.updateAutomatic
                    onToggled: page.app.backend.setUpdateAutomatic(checked)
                }
            }
        }
    }

    Surface {
        theme: page.app.theme
        Layout.fillWidth: true
        contentItem: ColumnLayout {
            spacing: 18
            SectionHeading { theme: page.app.theme; title: "Appearance"; Layout.fillWidth: true }
            SettingRow {
                theme: page.app.theme
                title: "Theme"
                description: "Choose how this window looks."
                Layout.fillWidth: true
                ChoiceBox {
                    objectName: "appearanceMode"
                    theme: page.app.theme
                    Layout.preferredWidth: 180
                    Accessible.name: "Theme"
                    readonly property var modes: ["system", "light", "dark"]
                    model: ["Use system theme", "Light", "Dark"]
                    currentIndex: modes.indexOf(page.app.appearanceMode)
                    onActivated: function(index) { page.app.appearanceMode = modes[index]; }
                }
            }
            SettingRow {
                theme: page.app.theme
                title: "Reduce transparency"
                description: "Use solid backgrounds for the sidebar, workspace and toolbar."
                Layout.fillWidth: true
                VerifiedSwitch {
                    objectName: "reduceTransparencyAction"
                    theme: page.app.theme
                    backend: page.app.backend
                    Accessible.name: "Reduce transparency"
                    reportedChecked: page.app.reduceTransparency
                    onToggled: page.app.reduceTransparency = checked
                }
            }
        }
    }
}
