# IZI360 — Extension SketchUp
# Export de scènes 360° vers IZI360
# Version 1.0

require 'sketchup'
require 'extensions'

module IZI360
  EXTENSION = SketchupExtension.new('IZI360 — Export 360°', 'izi360_cubemap/main')
  EXTENSION.description = 'Exportez vos scènes SketchUp en panoramas 360° directement dans votre compte IZI360.'
  EXTENSION.version     = '1.0.0'
  EXTENSION.creator     = 'Les Créateurs 3D'
  Sketchup.register_extension(EXTENSION, true)
end
