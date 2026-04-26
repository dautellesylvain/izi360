# IZI360 Markers — Loader
# Charge l'extension de placement de markers pour visites virtuelles

require 'sketchup'
require 'extensions'

module IZI360
  module Markers

    EXTENSION = SketchupExtension.new(
      'IZI360 Markers',
      File.join(File.dirname(__FILE__), 'izi360_markers', 'main.rb')
    )
    EXTENSION.description = 'Créez des visites virtuelles 360° directement dans SketchUp en plaçant des markers et en définissant le parcours.'
    EXTENSION.version     = '1.0.0'
    EXTENSION.copyright   = '2025 IZI360'
    EXTENSION.creator     = 'IZI360'

    Sketchup.register_extension(EXTENSION, true)

  end
end
