module vulture.jp/appname/core

go 1.26.3

require (
	golang.org/x/mobile v0.0.0-20261117202452-47699113848a
	golang.org/x/mod v0.43.0
)

require golang.org/x/sys v0.50.0

require (
	github.com/traefik/yaegi/v2 v2.0.1
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/tools v0.53.0 // indirect
)

replace github.com/traefik/yaegi/v2 => ../build/yaegi-v2
