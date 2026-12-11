# PlantUML

Nothing is bundled to draw a `plantuml` block: until you choose a way, it stays a code block. Choose one in **Folio ▸ Settings…** (⌘,), on the **Diagrams** tab, under *Draw PlantUML with*:

- **A command on this Mac.** Install PlantUML (`brew install plantuml`) and leave the field empty to run `plantuml`, or enter another command, such as `java -jar /path/to/plantuml.jar`. It is run as `<command> -pipe -tpng`, with Homebrew's folders on its PATH. The diagram stays on this Mac. The line under the field says where the command was found, or that it was not.
- **A PlantUML server.** Enter its address, such as `https://plantuml.example.com/plantuml`. The text of each diagram is sent to it.
- **Off.** Blocks show as code.

A change draws the open previews again.

The settings are kept in the app's defaults, so they can also be set from a terminal:

```bash
defaults write dev.folio.Folio PlantUMLCommand plantuml          # or: "java -jar /path/plantuml.jar"
defaults write dev.folio.Folio PlantUMLServer https://plantuml.example.com/plantuml
defaults write dev.folio.Folio PlantUML command                  # off, command or server
```

- Without `PlantUML`, a command wins over a server, and neither set is off.
- You can also pass `-PlantUMLCommand …`, `-PlantUMLServer …` or `-PlantUML …` on the command line.

Fenced `mermaid` blocks need no setting: the app draws them with its hidden diagram page ([preview](../architecture/preview.md)).
