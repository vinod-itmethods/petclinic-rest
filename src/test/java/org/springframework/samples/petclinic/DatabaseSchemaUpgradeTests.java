package org.springframework.samples.petclinic;

import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.core.io.ClassPathResource;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.jdbc.datasource.init.ResourceDatabasePopulator;
import org.springframework.samples.petclinic.security.PasswordEncoderConfig;

import static org.junit.jupiter.api.Assertions.assertEquals;

class DatabaseSchemaUpgradeTests {

    @ParameterizedTest
    @CsvSource({"mysql, MySQL", "postgres, PostgreSQL"})
    void shouldWidenExistingPasswordColumn(String platform, String mode) {
        DriverManagerDataSource dataSource = new DriverManagerDataSource(
            "jdbc:h2:mem:upgrade-" + platform + ";MODE=" + mode + ";DB_CLOSE_DELAY=-1", "sa", "");
        JdbcTemplate jdbcTemplate = new JdbcTemplate(dataSource);
        jdbcTemplate.execute("create table users (username varchar(20) primary key, password varchar(60) not null)");
        String legacyPassword = "x".repeat(60);
        jdbcTemplate.update("insert into users (username, password) values (?, ?)", "existing", legacyPassword);

        ResourceDatabasePopulator schema = new ResourceDatabasePopulator(
            new ClassPathResource("db/" + platform + "/schema.sql"));
        schema.execute(dataSource);
        schema.execute(dataSource);

        assertEquals(legacyPassword, jdbcTemplate.queryForObject(
            "select password from users where username=?", String.class, "existing"));
        String encodedPassword = new PasswordEncoderConfig().passwordEncoder().encode("password");
        jdbcTemplate.update("update users set password=? where username=?", encodedPassword, "existing");
        assertEquals(encodedPassword, jdbcTemplate.queryForObject(
            "select password from users where username=?", String.class, "existing"));
    }
}
