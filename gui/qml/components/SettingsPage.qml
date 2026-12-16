import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: page
    objectName: "settingsPage"
    required property var app
    signal setupRequested()
    spacing: 16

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
