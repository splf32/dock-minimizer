APP_NAME := DockMinimizer
APP_DIR  := $(APP_NAME).app
SRC      := main.swift
ICON     := icon.icns

.PHONY: all clean run dmg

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

DMG_NAME    := $(APP_NAME)-Installer
	DMG_FILE    := $(DMG_NAME).dmg
	STAGING_DIR := /tmp/$(APP_NAME)-dmg-staging

dmg: $(APP_DIR)
	@echo "Creating DMG installer..."
	@rm -rf "$(STAGING_DIR)" "$(DMG_FILE)"
	@mkdir -p "$(STAGING_DIR)"
	@cp -R "$(APP_DIR)" "$(STAGING_DIR)/"
	@ln -s /Applications "$(STAGING_DIR)/Applications"
	@hdiutil create \
		-volname "$(APP_NAME)" \
		-srcfolder "$(STAGING_DIR)" \
		-ov \
		-format UDZO \
		"$(DMG_FILE)" > /dev/null
	@rm -rf "$(STAGING_DIR)"
	@echo "✅ Created $(DMG_FILE)"

clean:
	rm -rf "$(APP_DIR)" "$(DMG_FILE)"
	@echo "🧹 Cleaned"
