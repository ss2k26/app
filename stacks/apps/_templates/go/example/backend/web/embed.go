// Package web holds the built SPA (vite build output) compiled into the binary.
package web

import "embed"

//go:embed all:dist
var Dist embed.FS
