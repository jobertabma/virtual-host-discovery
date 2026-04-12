require 'net/http'
require 'openssl'
require 'stringio'
require 'thread'   # for Queue and Mutex

def get_option(key)
  selected = ARGV.select do |argument|
    argument.start_with?(format('--%s=', key))
  end.first

  return unless selected

  selected.split('=').last
end

def write_results(result, file_path)
  begin
    puts " Start writing final results"
    File.open(file_path, "wb") { |f| f.write(result) }
    puts " Finish writing final results"
  rescue IOError => e
    puts e
  end
end

ip_address = get_option('ip')
host = get_option('host')
ignore_http_codes = get_option('ignore-http-codes') || '404'
ignore_content_length = get_option('ignore-content-length') || 0
wordlist_file = get_option('wordlist') || 'wordlist'
ssl = get_option('ssl') || 'off'
port = get_option('port') || (ssl == 'on' ? 443 : 80)
output = get_option('output') || 'output.txt'
threads = (get_option('t') || get_option('threads') || 10).to_i

if ip_address.nil? || host.nil?
  puts 'Usage: ruby scan.rb --ip=<ip-address> --host=<host>'
  puts ''
  puts '  Arguments'
  puts '    --ip=<ip-address>'
  puts '    --host=<host>'
  puts '    --port=<port>'
  puts '    --ignore-http-codes=<comma separated list of http codes>'
  puts '    --ignore-content-length=<value>'
  puts '    --wordlist=<file location>'
  puts '    --ssl=<on|off>'
  puts '    --output=<output - default output.txt>'
  puts '    -t, --threads=<number>  (default 10)'
  exit
end

port = port.to_i
ignore_http_codes = ignore_http_codes.split(',').map(&:to_i)
ignore_content_length = ignore_content_length.to_i

# Load wordlist
wordlist = IO.read(File.expand_path(wordlist_file)).split("\n")

# Thread-safe output collection
output_mutex = Mutex.new
results = StringIO.new
progress_counter = 0
total = wordlist.size

puts "Starting scan with #{threads} threads on #{total} hosts..."

# Work queue
queue = Queue.new
wordlist.each { |vhost| queue << vhost }

# Worker threads
workers = (1..threads).map do
  Thread.new do
    # Each thread gets its own HTTP connection for efficiency
    Net::HTTP.start(ip_address, port,
                    use_ssl: ssl == 'on',
                    verify_mode: OpenSSL::SSL::VERIFY_NONE) do |http|
      while (virtual_host = queue.pop(true) rescue nil)
        hostname = virtual_host.gsub('%s', host)
        request = Net::HTTP::Head.new('/')
        request['Host'] = port == 80 ? hostname : format('%s:%d', hostname, port)
        request['Accept'] = '*/*'

        begin
          response = http.request(request)
        rescue StandardError => e
          output_mutex.synchronize do
            results << "Error: #{hostname} - #{e.message}\n"
            $stderr.puts "Error: #{hostname} - #{e.message}"
          end
          next
        end

        next if ignore_http_codes.include?(response.code.to_i)
        next if ignore_content_length > 0 && ignore_content_length == response['content-length'].to_i

        # Build output block
        block = "Found: #{hostname} (#{response.code})\n"
        response.to_hash.each do |header, values|
          block << " #{header}:\n"
          values.each { |v| block << " #{v}\n" }
        end
        block << "\n"

        # Thread-safe console printing and result collection
        output_mutex.synchronize do
          print block
          results << block
          progress_counter += 1
          # Optional progress indicator (overwrites same line)
          # print "\rProgress: #{progress_counter}/#{total}" if progress_counter % 10 == 0
        end
      end
    end
  end
end

# Wait for all threads to finish
workers.each(&:join)

puts "\nScan completed."

# Write final results to file
write_results(results.string, output)