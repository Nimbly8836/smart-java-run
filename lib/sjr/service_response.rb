# frozen_string_literal: true

module SJR
  module ServiceResponse
    module_function

    def ok(action:, project_root:, data: {}, warnings: [])
      {
        ok: true,
        action: action,
        project_root: File.expand_path(project_root),
        data: data,
        warnings: warnings,
        error: nil
      }
    end

    def error(action:, project_root:, code:, message:, data: {}, warnings: [])
      {
        ok: false,
        action: action,
        project_root: File.expand_path(project_root),
        data: data,
        warnings: warnings,
        error: {
          code: code,
          message: message
        }
      }
    end
  end
end
