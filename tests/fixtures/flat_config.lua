-- Flat config (no group, columns or brightness_levels): must behave exactly like the upstream plugin.
return {
    show_setup_hint = false,
    host = "ha.example.invalid",
    port = 8123,
    https = false,
    token = "TEST_TOKEN",

    entities = {
        {
            label = "Reading Lamp → turn_on",
            action = "light.turn_on",
            target = "light.reading_lamp",
        },
        {
            label = "Evening Mood Lights",
            action = "light.turn_on",
            target = { label_id = "evening_mood" },
            data = { brightness = 120, color_name = "warmwhite" },
        },
        {
            label = "Outside Temperature",
            target = "sensor.temperature_outside",
            attributes = { "state", "unit_of_measurement" },
        },
        {
            label = "Inside Temperature",
            template = "{{ 25 }}",
        },
        {
            label = "Broken entry",
            target = "light.nothing_to_do",
        },
        {
            target = "light.no_label",
            action = "light.toggle",
        },
    },
}
