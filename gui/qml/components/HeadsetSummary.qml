import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Surface {
    id: summary
    required property var app
    theme: app.theme
    objectName: "headsetSummary"
    readonly property var device: app.device
    readonly property var battery: device.battery ? device.battery.percent : null
    readonly property bool hasBattery: device.connected === true && Number.isInteger(battery) && battery >= 0 && battery <= 100
    padding: app.compactNavigation ? 14 : 20
    contentItem: RowLayout {
        spacing: summary.app.compactNavigation ? 12 : 18
        Rectangle {
            implicitWidth: summary.app.compactNavigation ? 44 : 54; implicitHeight: implicitWidth
            radius: 12; color: summary.app.theme.accentSurface
            LineIcon { anchors.centerIn: parent; width: parent.width * 0.60; height: width; kind: "headset"; strokeColor: summary.app.theme.accentText }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 5
            Text {
                objectName: "headsetName"
                text: summary.device.connected && summary.device.device_name ? summary.device.device_name : "INZONE H9 II"
                textFormat: Text.PlainText; wrapMode: Text.WordWrap; Layout.fillWidth: true
                color: summary.app.theme.text; font.pixelSize: summary.app.compactNavigation ? 17 : 21; font.weight: Font.DemiBold
            }
            Text {
                text: summary.app.state.device_error ? "Headset status unavailable" : summary.device.connected ? "Connected via USB transceiver" : "Headset disconnected"
                textFormat: Text.PlainText; wrapMode: Text.WordWrap; Layout.fillWidth: true
                color: summary.app.theme.secondaryText; font.pixelSize: 12
            }
        }
        ColumnLayout {
            spacing: 5
            Layout.maximumWidth: summary.availableWidth * 0.38
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 6
                ProgressBar {
                    id: meter
                    objectName: "batteryMeter"
                    visible: summary.hasBattery
                    from: 0; to: 100; value: summary.hasBattery ? summary.battery : 0
                    Accessible.name: "Headset battery"
                    Layout.preferredWidth: 26; Layout.preferredHeight: 12
                    padding: 2
                    background: Rectangle { radius: 3; color: summary.app.theme.surface; border.color: summary.app.theme.controlBorder }
                    contentItem: Item {
                        Rectangle { width: parent.width * meter.position; height: parent.height; radius: 1; color: summary.app.theme.success }
                    }
                }
                Text {
                    text: summary.hasBattery ? summary.battery + "% battery" : "Battery unavailable"
                    textFormat: Text.PlainText; font.pixelSize: 13; font.weight: Font.Medium; color: summary.app.theme.text
                }
            }
            Text {
                text: summary.app.state.active_profile ? "Active · " + summary.app.profileName(summary.app.state.active_profile) : "No active profile"
                textFormat: Text.PlainText; font.pixelSize: 12; color: summary.app.theme.accentText
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; wrapMode: Text.WrapAnywhere
            }
        }
    }
}
