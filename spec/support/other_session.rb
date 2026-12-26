# A second session of the database, as another process has one: an advisory
# lock it holds is taken for the session the examples run in.
module OtherSession
  # For the block, and closed after it.
  def other_session
    connection = open_session
    yield connection
  ensure
    connection&.close
  end

  # For an example that closes it itself.
  def open_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
  end
end

RSpec.configure { |config| config.include OtherSession }
