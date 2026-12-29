import SwiftUI

/// Where to put the simulator: latitude and longitude, or the points of a route in one field. `text` holds either, as
/// `Route` reads it.
struct PlaceFields: View {
    @Binding var text: String
    var submit: () -> Void = {}
    @State private var route = false

    var body: some View {
        let point = Route.fields(text)
        HStack(spacing: 6) {
            if route || point == nil {
                TextField("place.route", text: $text, prompt: Text(verbatim: "lat,lon lat,lon …"))
                    .accessibilityLabel("place.route")
            } else {
                part("place.latitude", \.latitude)
                part("place.longitude", \.longitude)
            }
            Button(
                LocalizedStringKey(route ? "place.one_point" : "place.several"),
                systemImage: route ? "mappin.and.ellipse" : "point.topleft.down.to.point.bottomright.curvepath"
            ) { route.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help(LocalizedStringKey(route ? "place.one_point" : "place.several"))
            .disabled(point == nil)  // a route would lose its points
        }
        .labelsHidden().onSubmit(submit)
        // It stays a route while its points are being deleted: the field must not change under the cursor.
        .onChange(of: point == nil, initial: true) { _, several in if several { route = true } }
    }

    private func part(_ name: LocalizedStringKey, _ part: WritableKeyPath<Route.Point, String>) -> some View {
        TextField(
            name,
            text: Binding(
                get: { Route.fields(text)?[keyPath: part] ?? "" },
                set: { new in text = Route.typed(new, in: part, of: text) }),
            prompt: Text(name)
        )
        .accessibilityLabel(name)
    }
}
