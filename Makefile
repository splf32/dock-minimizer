APP_NAME := DockMinimizer
APP_DIR  := $(APP_NAME).app
SRC      := main.swift
ICON     := icon.icns

.PHONY: all clean run

all: $(APP_DIR)

$(ICON): gen_icon.swift
	@echo "Generating app icon..."
	@swiftc -o /tmp/gen_icon gen_icon.swift && /tmp/gen_icon
	@iconutil -c icns icon.iconset
	@rm -rf /tmp/gen_icon
	@echo "✅ Icon generated"

$(APP_DIR): $(SRC) Info.plist $(ICON)
	@mkdir -p "$(APP_DIR)/Contents/MacOS"
	@mkdir -p "$(APP_DIR)/Contents/Resources"
	swiftc -o "$(APP_DIR)/Contents/MacOS/$(APP_NAME)" \
		$(SRC) \
		-framework Cocoa \
		-framework ApplicationServices \
		-framework ServiceManagement
	cp Info.plist "$(APP_DIR)/Contents/Info.plist"
	cp $(ICON) "$(APP_DIR)/Contents/Resources/"
	@echo "\n✅ Built $(APP_DIR)"

run: $(APP_DIR)
	@open "$(APP_DIR)"

clean:
	rm -rf "$(APP_DIR)"
	@echo "🧹 Cleaned"
