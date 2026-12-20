import QtQuick
import QtQuick.Controls.Basic

// Scrolls a Flickable by the same distance for every wheel notch.
//
// Qt Quick turns each wheel event into a flick whose distance grows with the square of the
// event's angle. A high-resolution wheel splits one 120-unit notch into smaller events, so
// eight 15-unit events scroll about a fifth of what one 120-unit event does. This overlay
// moves the view by wheelScrollLines × 24 pixels per notch, the distance Qt gives a single
// notch, however the wheel splits it.
//
// Qt's Wayland plugin reports every pointer of a seat as a touchpad, so the device type
// cannot tell a wheel from a touchpad. Touchpad gestures carry a pixel delta; those events
// are declined and reach Flickable's kinetic scrolling. The overlay accepts no buttons, so
// clicks, drags and hover reach the controls underneath.
//
// Moving contentY directly does not make the Flickable "moving", so the overlay shows the
// scroll bar itself while it scrolls. A ScrollView attaches its bar to itself, not to its
// Flickable: pass it as scrollBar.
//
// Declare it inside the Flickable, ListView or ScrollView it scrolls.
MouseArea {
    id: area
    required property Flickable flickable
    property ScrollBar scrollBar: flickable ? flickable.ScrollBar.vertical : null
    parent: flickable
    anchors.fill: parent
    z: 1000
    acceptedButtons: Qt.NoButton
    readonly property real pixelsPerNotch: Math.max(1, Qt.styleHints.wheelScrollLines) * 24
    NumberAnimation {
        id: scroll
        target: area.flickable
        property: "contentY"
        duration: 120
        easing.type: Easing.OutCubic
        onRunningChanged: {
            const bar = area.scrollBar;
            if (bar)
                bar.active = running || bar.hovered || bar.pressed;
        }
    }
    onWheel: function(wheel) {
        const view = area.flickable;
        if (!view || !view.interactive || wheel.angleDelta.y === 0
                || wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0) {
            wheel.accepted = false;
            return;
        }
        const top = view.originY - view.topMargin;
        const bottom = Math.max(top, view.originY + view.contentHeight + view.bottomMargin - view.height);
        const start = scroll.running ? scroll.to : view.contentY;
        const destination = Math.min(bottom, Math.max(top, start - wheel.angleDelta.y / 120 * pixelsPerNotch));
        view.cancelFlick();
        scroll.stop();
        if (Math.abs(destination - view.contentY) < 0.5) {
            view.contentY = destination;
            return;
        }
        scroll.from = view.contentY;
        scroll.to = destination;
        scroll.start();
    }
}
