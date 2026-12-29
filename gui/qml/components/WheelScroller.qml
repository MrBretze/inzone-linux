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
// The overlay sits above its view's content, so it also sees wheel events meant for a view
// nested inside. It declines them while the nested view can still scroll that way, and it
// declines events its own view cannot follow, at a bound or with nothing to scroll, so an
// enclosing view or control receives them.
//
// Moving contentY directly does not make the Flickable "moving", so the overlay shows the
// scroll bar itself while it scrolls: a Binding holds the bar's policy at AlwaysOn and then
// restores it. It leaves `active` alone; the Basic style binds the two bars' `active` to each
// other, so forcing it would latch both bars on. A ScrollView attaches its bar to itself, not
// to its Flickable: pass it as scrollBar.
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
    // Decided when an animation starts, so the Binding does not depend on the policy it sets.
    property bool showsScrollBar: false
    NumberAnimation {
        id: scroll
        target: area.flickable
        property: "contentY"
        duration: 120
        easing.type: Easing.OutCubic
    }
    Binding {
        target: area.scrollBar
        property: "policy"
        value: ScrollBar.AlwaysOn
        when: scroll.running && area.showsScrollBar
        restoreMode: Binding.RestoreBindingOrValue
    }
    // Where a wheel delta takes a view that is at start, within its bounds.
    function destination(view, start, delta) {
        const top = view.originY - view.topMargin;
        const bottom = Math.max(top, view.originY + view.contentHeight + view.bottomMargin - view.height);
        return Math.min(bottom, Math.max(top, start - delta / 120 * pixelsPerNotch));
    }
    function canScroll(view, delta) {
        return Math.abs(destination(view, view.contentY, delta) - view.contentY) >= 0.5;
    }
    // Whether a view nested under (x, y) can still scroll by delta. Its own overlay handles that.
    function nestedCanScroll(x, y, delta) {
        let item = area.flickable.contentItem;
        let point = area.mapToItem(item, x, y);
        while (item) {
            const child = item.childAt(point.x, point.y);
            if (!child)
                return false;
            point = item.mapToItem(child, point.x, point.y);
            if (child instanceof Flickable && child.interactive && canScroll(child, delta))
                return true;
            item = child;
        }
        return false;
    }
    // Handles one wheel event; returns whether the overlay used it.
    function handleWheel(wheel) {
        const view = area.flickable;
        const delta = wheel.angleDelta.y;
        if (!view || !view.interactive || delta === 0
                || wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0
                || nestedCanScroll(wheel.x, wheel.y, delta)) {
            wheel.accepted = false;
            return false;
        }
        const start = scroll.running ? scroll.to : view.contentY;
        const target = destination(view, start, delta);
        if (Math.abs(target - start) < 0.5) {
            // Already at, or on its way to, the bound in that direction.
            wheel.accepted = false;
            return false;
        }
        if (!scroll.running)
            showsScrollBar = scrollBar !== null && scrollBar.policy !== ScrollBar.AlwaysOff;
        view.cancelFlick();
        scroll.stop();
        scroll.from = view.contentY;
        scroll.to = target;
        scroll.start();
        wheel.accepted = true;
        return true;
    }
    onWheel: function(wheel) { handleWheel(wheel); }
}
