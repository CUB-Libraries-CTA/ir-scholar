// This is a manifest file that'll be compiled into application.js, which will include all the files
// listed below.
//
// Any JavaScript/Coffee file within this directory, lib/assets/javascripts, or any plugin's
// vendor/assets/javascripts directory can be referenced here using a relative path.
//
// It's not advisable to add code directly here, but if you do, it'll appear at the bottom of the
// compiled file. JavaScript code in this file should be added after the last require_* statement.
//
// Read Sprockets README (https://github.com/rails/sprockets#sprockets-directives) for details
// about supported directives.
//
//=
//= require turbolinks
//
// Required by Blacklight
//= require jquery
//= require jquery_ujs
//= require dataTables/jquery.dataTables
//= require dataTables/bootstrap/3/jquery.dataTables.bootstrap
//= require blacklight/blacklight
// openseadragon and blacklight_gallery must load before hyrax: almond.js (required by hyrax) rejects the
// anonymous AMD define() calls in OpenSeadragon/imagesLoaded/Masonry and aborts the whole bundle.
//= require openseadragon
//= require blacklight_gallery/default

//= require tinymce

//= require hyrax
//= require bulkrax_turbolinks_compatibility
//= stub bulkrax/entries
//= require bulkrax/application
//= require bulkrax_entries_compatibility
//= require bulkrax_turbolinks_compatibility_restore
//= require_tree .
