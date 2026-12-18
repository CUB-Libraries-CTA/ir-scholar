// CUBL Change: chunked uploads with automatic retry for the Hyrax uploader.
//
// config/initializers/hyrax.rb sets Hyrax.config.uploader.maxChunkSize, which makes jQuery File
// Upload send a large file as a series of POSTs with a Content-Range header. These handlers:
//   * send the server's upload id with every chunk after the first, so the server appends the
//     chunk to the same file (see config/initializers/hacks/uploads_controller.rb)
//   * retry a failed chunk with backoff, resuming from the byte count the server reports in its
//     Range header
//
// They listen on document for the widget's bubbling events instead of being passed as uploader
// options, so they work whether this file loads before or after hyrax.js.
(function ($) {
  'use strict';

  var MAX_RETRIES = 8;
  var FIRST_RETRY_DELAY_MS = 2000;
  var MAX_RETRY_DELAY_MS = 30000;

  // Retry network errors and timeouts (status 0), server errors, and 416s, which carry the
  // server's byte count. Don't retry user aborts or other client errors such as 403, 404 and 413.
  function isRetryable(data) {
    var status = data.jqXHR && data.jqXHR.status;
    if (data.errorThrown === 'abort') { return false; }
    return !status || status >= 500 || status === 416;
  }

  function serverBytes(widget, data) {
    if (!data.jqXHR || !data.jqXHR.getResponseHeader) { return undefined; }
    return widget._getUploadedBytes(data.jqXHR);
  }

  function widgetFor(e) {
    return $(e.target).data('blueimp-fileupload') || $(e.target).data('fileupload');
  }

  $(document).on('fileuploadchunksend', function (e, data) {
    var uploadId = data.files[0].hyraxUploadId;
    if (uploadId) {
      data.url = data.url.split('?')[0] + '?' + $.param({ upload_id: uploadId });
    }
  });

  $(document).on('fileuploadchunkdone', function (e, data) {
    data.files[0].hyraxUploadId = data.result.files[0].id;
    data.files[0].hyraxRetries = 0;
  });

  $(document).on('fileuploadfail', function (e, data) {
    var widget = widgetFor(e);
    var file = data.files[0];
    var retries = file.hyraxRetries || 0;

    if (!widget || retries >= MAX_RETRIES || !isRetryable(data)) {
      file.hyraxRetries = 0;
      return; // jQuery File Upload shows the error as usual
    }
    // Stop jQuery File Upload's UI from showing the error (it checks isDefaultPrevented)
    e.preventDefault();
    file.hyraxRetries = retries + 1;
    // Count the waiting retry as an active upload, so Hyrax keeps the Save button disabled
    widget._active += 1;
    file.hyraxRetry = {
      widget: widget,
      timer: window.setTimeout(function () {
        file.hyraxRetry = null;
        widget._active -= 1;
        data.uploadedBytes = serverBytes(widget, data) || data.uploadedBytes || 0;
        data.data = null;
        data.submit();
      }, Math.min(FIRST_RETRY_DELAY_MS * Math.pow(2, retries), MAX_RETRY_DELAY_MS))
    };
  });

  // jQuery File Upload's cancel button can't abort a retry that is still waiting on its timer
  $(document).on('click', '.template-upload .cancel', function (e) {
    var data = $(this).closest('.template-upload').data('data');
    var retry = data && data.files[0].hyraxRetry;
    if (!retry) { return; }
    window.clearTimeout(retry.timer);
    data.files[0].hyraxRetry = null;
    retry.widget._active -= 1;
    data.errorThrown = 'abort';
    retry.widget._trigger('fail', e, data);
    if (retry.widget._active === 0) { retry.widget._trigger('stop'); }
  });
})(jQuery);
