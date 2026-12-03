# Structured application events. Each event is one log line with a stable
# `event` name plus key/value context; the production formatter emits JSON.
# Never pass secrets (tokens, passwords, cookies) as context.
module EventLog
  module_function

  def info(event, **context) = write(:info, event, context)
  def warn(event, **context) = write(:warn, event, context)
  def error(event, **context) = write(:error, event, context)

  def write(level, event, context)
    # A JSON string rather than a Hash: tagged logging prepends the request ID
    # as text, which would otherwise turn the Hash into its inspect form.
    Rails.logger.public_send(level) { { event: event }.merge(context.compact).to_json }
  end
end
