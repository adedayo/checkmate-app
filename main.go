package main

import (
	"embed"
	"fmt"
	"io/fs"
	"log"
	"os"

	"checkmate-app/pkg/version"

	"github.com/wailsapp/wails/v3/pkg/application"
)

//go:embed all:frontend/dist/frontend/browser
var assets embed.FS

func main() {
	build := version.Get()
	if len(os.Args) > 1 && (os.Args[1] == "--version" || os.Args[1] == "-version" || os.Args[1] == "version") {
		fmt.Printf("CheckMate %s (%s)\n", build.Version, build.Platform)
		return
	}
	log.Printf("CheckMate %s (%s)", build.Version, build.Platform)

	appService := NewApp()

	distFS, err := fs.Sub(assets, "frontend/dist/frontend/browser")
	if err != nil {
		log.Fatalf("failed to locate embedded frontend assets: %v", err)
	}

	app := application.New(application.Options{
		Name:        "CheckMate",
		Description: "Local SAST and secret exposure intelligence desktop engine.",
		Services: []application.Service{
			application.NewService(appService),
		},
		Assets: application.AssetOptions{
			Handler: application.AssetFileServerFS(distFS),
		},
		Mac: application.MacOptions{
			ApplicationShouldTerminateAfterLastWindowClosed: true,
		},
	})

	app.Window.NewWithOptions(application.WebviewWindowOptions{
		Title:            "CheckMate",
		Width:            1280,
		Height:           800,
		BackgroundColour: application.NewRGBA(27, 38, 54, 255),
		URL:              "/",
		Mac: application.MacWindow{
			Backdrop: application.MacBackdropTranslucent,
			TitleBar: application.MacTitleBarDefault,
		},
	})

	if err := app.Run(); err != nil {
		log.Fatal("wails run failed:", err)
	}
}
