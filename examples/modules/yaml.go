// Read and write YAML (gopkg.in/yaml.v3)
package main

import (
	"fmt"

	"gopkg.in/yaml.v3"
)

type Config struct {
	Name  string   `yaml:"name"`
	Port  int      `yaml:"port"`
	Tags  []string `yaml:"tags"`
	Debug bool     `yaml:"debug"`
}

const input = `
name: sample
port: 8080
tags: [a, b]
debug: true
`

func main() {
	var c Config
	if err := yaml.Unmarshal([]byte(input), &c); err != nil {
		fmt.Println("error:", err)
		return
	}
	fmt.Printf("%+v\n", c)

	c.Port = 9090
	out, _ := yaml.Marshal(c)
	fmt.Print(string(out))
}

// Output:
// {Name:sample Port:8080 Tags:[a b] Debug:true}
// name: sample
// port: 9090
// tags:
//     - a
//     - b
// debug: true
